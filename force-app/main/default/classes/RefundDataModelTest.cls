@IsTest
private class RefundDataModelTest {
    // ---- builders ----

    private static Id refundRecordType() {
        return Schema.SObjectType.Case.getRecordTypeInfosByDeveloperName().get('Refund_Rejection').getRecordTypeId();
    }

    private static Entry__c newEntry() {
        Account importer = new Account(Name = 'Test Importer');
        insert importer;
        Entry__c entry = new Entry__c(Name = 'Test entry', Entry_Number__c = 'TST-0000001-1', Importer__c = importer.Id);
        insert entry;
        return entry;
    }

    private static Draft_Action__c newDraft() {
        // Approval runs the rules again, so the diagnosis must be one the rules really give today
        Test.loadData(Refund_Rule__c.SObjectType, 'Refund_Rules');
        Case c = new Case(
            RecordTypeId = refundRecordType(), Entry__c = newEntry().Id, Error_Message__c = 'UNABLE TO CALCULATE DUTY-\'X\' DUTY COMP CODE'
        );
        insert c;
        Diagnosis__c diagnosis = new Diagnosis__c(Case__c = c.Id, Route__c = 'RESUBMIT');
        insert diagnosis;
        Draft_Action__c draft = new Draft_Action__c(
            Diagnosis__c = diagnosis.Id, Approval_Status__c = 'Requested', Requested_By__c = UserInfo.getUserId()
        );
        insert draft;
        // Default DML is user mode, and the master-detail parent is not updateable: hand back a record without it
        return [SELECT Id, Requested_By__c, Approval_Status__c FROM Draft_Action__c WHERE Id = :draft.Id];
    }

    // Uses one Salesforce licence: call at most once per test
    private static User newUser(String permissionSetName) {
        return newUser('Minimum Access - Salesforce', permissionSetName);
    }

    private static User newUser(String profileName, String permissionSetName) {
        User u;
        System.runAs(new User(Id = UserInfo.getUserId())) {
            String unique = 'refund.' + UUID.randomUUID().toString();
            u = new User(
                ProfileId = [SELECT Id FROM Profile WHERE Name = :profileName].Id,
                Username = unique + '@example.com', Email = 'refund.test@example.com', Alias = 'rtest', LastName = 'RefundTest',
                TimeZoneSidKey = 'America/Los_Angeles', LocaleSidKey = 'en_US', LanguageLocaleKey = 'en_US', EmailEncodingKey = 'UTF-8'
            );
            insert u;
            if (permissionSetName != null) {
                insert new PermissionSetAssignment(
                    AssigneeId = u.Id,
                    PermissionSetId = [SELECT Id FROM PermissionSet WHERE Name = :permissionSetName].Id
                );
            }
        }
        return u;
    }

    private static void assertBlockedByValidation(SObject record, String why) {
        try {
            if (record.Id == null) {
                insert record;
            } else {
                update record;
            }
            Assert.fail(why + ': expected a validation rule to block this');
        } catch (DmlException e) {
            Assert.areEqual(StatusCode.FIELD_CUSTOM_VALIDATION_EXCEPTION, e.getDmlType(0), why + ': ' + e.getMessage());
        }
    }

    // Object or field access denial from user-mode DML, as opposed to a validation rule or bad data
    private static void assertAccessDenied(SObject record, String why) {
        try {
            if (record.Id == null) {
                insert as user record;
            } else {
                update as user record;
            }
            Assert.fail(why + ': expected an access error');
        } catch (Exception e) {
            Assert.isTrue(e.getMessage().containsIgnoreCase('access') || e.getMessage().contains('not allowed'), why + ': ' + e.getTypeName() + ' ' + e.getMessage());
            Assert.isFalse(e.getMessage().contains('FIELD_CUSTOM_VALIDATION_EXCEPTION'), why + ': ' + e.getMessage());
        }
    }

    // ---- tests ----

    @IsTest
    static void entryIsRequiredOnlyForRefundCases() {
        assertBlockedByValidation(new Case(RecordTypeId = refundRecordType()), 'Refund case without an entry');
        // Holders of a refund permission set default to the refund record type, so use someone without one
        User outsider = newUser('Standard User', null);
        System.runAs(outsider) {
            Case other = new Case(Subject = 'Unrelated case');
            insert other;
            Assert.isNotNull(other.Id, 'Other cases do not need an entry');
        }
    }

    @IsTest
    static void ieepaRollUpIgnoresOtherLines() {
        Entry__c entry = newEntry();
        insert new List<Entry_Line__c>{
            new Entry_Line__c(Entry__c = entry.Id, Is_IEEPA__c = true, Duty_Paid__c = 100),
            new Entry_Line__c(Entry__c = entry.Id, Is_IEEPA__c = true, Duty_Paid__c = 50),
            new Entry_Line__c(Entry__c = entry.Id, Is_IEEPA__c = false, Duty_Paid__c = 999)
        };
        Assert.areEqual(150, [SELECT IEEPA_Duty__c FROM Entry__c WHERE Id = :entry.Id].IEEPA_Duty__c, 'Only IEEPA lines are summed');
    }

    @IsTest
    static void requesterCannotAlsoBeApprover() {
        Draft_Action__c draft = newDraft();
        // The requester holds the permission, so only the requester/approver rule can fire
        User broker = newUser('Refund_Broker');
        draft.Requested_By__c = broker.Id;
        update draft;

        System.runAs(broker) {
            try {
                update as user new Draft_Action__c(Id = draft.Id, Approval_Status__c = 'Approved');
                Assert.fail('Same requester and approver: expected a validation rule to block this');
            } catch (DmlException e) {
                Assert.areEqual(StatusCode.FIELD_CUSTOM_VALIDATION_EXCEPTION, e.getDmlType(0), e.getMessage());
                Assert.isTrue(e.getMessage().contains('different from the requester'), e.getMessage());
            }
        }
    }

    @IsTest
    static void approvalAndRejectionNeedTheCustomPermission() {
        Assert.isFalse(FeatureManagement.checkPermission('Approve_Refund_Drafts'), 'The running admin must not hold it');
        Draft_Action__c draft = newDraft();
        // Another user requested it, so only the permission rule can fire
        draft.Requested_By__c = newUser('Refund_Analyst').Id;
        update draft;

        assertBlockedByValidation(new Draft_Action__c(
            Id = draft.Id, Approval_Status__c = 'Approved', Approved_By__c = UserInfo.getUserId(), Approved_On__c = System.now()
        ), 'Approve without permission');
        assertBlockedByValidation(new Draft_Action__c(Id = draft.Id, Approval_Status__c = 'Rejected'), 'Reject without permission');
    }

    @IsTest
    static void brokerCanApproveAnotherUsersRequest() {
        Draft_Action__c draft = newDraft();
        Id diagnosisId = [SELECT Diagnosis__c FROM Draft_Action__c WHERE Id = :draft.Id].Diagnosis__c;
        User broker = newUser('Refund_Broker');

        System.runAs(broker) {
            assertAccessDenied(new Diagnosis__c(Route__c = 'RESUBMIT'), 'Broker creating a diagnosis');
            assertAccessDenied(new Diagnosis_Citation__c(Diagnosis__c = diagnosisId, Notice_Number__c = 'X'), 'Broker creating a citation');
            // Real user-mode edit of the one field the broker may change
            update as user new Draft_Action__c(Id = draft.Id, Approval_Status__c = 'Rejected');
            update as user new Draft_Action__c(Id = draft.Id, Approval_Status__c = 'Requested');
            assertAccessDenied(new Draft_Action__c(Id = draft.Id, Approved_By__c = broker.Id), 'Broker cannot type the approver');
            // Status alone: the trigger stamps the approver and time, which the broker can't type
            update as user new Draft_Action__c(Id = draft.Id, Approval_Status__c = 'Approved');
        }

        Draft_Action__c saved = [SELECT Approval_Status__c, Approved_By__c FROM Draft_Action__c WHERE Id = :draft.Id];
        Assert.areEqual('Approved', saved.Approval_Status__c, 'Approved by a different user');
        Assert.areEqual(broker.Id, saved.Approved_By__c, 'Approver recorded');
    }

    @IsTest
    static void analystCannotApproveOrEditRulesOrRawNotes() {
        Draft_Action__c draft = newDraft();
        Refund_Rule__c rule = new Refund_Rule__c(
            Name = 'TEST-01', Rule_Key__c = 'TEST-01', Conditions__c = '[]',
            Effective_From__c = Date.newInstance(2026, 1, 1), Deadline_Basis__c = 'None'
        );
        insert rule;
        Broker_Note__c note = new Broker_Note__c(Raw_Text__c = 'Original text');
        insert note;
        Id diagnosisId = [SELECT Diagnosis__c FROM Draft_Action__c WHERE Id = :draft.Id].Diagnosis__c;
        User analyst = newUser('Refund_Analyst');

        System.runAs(analyst) {
            // Positive control: the user and permission set work
            insert as user new Broker_Note__c(Raw_Text__c = 'Analyst note');

            assertAccessDenied(new Diagnosis__c(Route__c = 'RESUBMIT'), 'Analyst creating a diagnosis');
            assertAccessDenied(new Diagnosis__c(Id = diagnosisId, Route__c = 'RESUBMIT'), 'Analyst editing a diagnosis');
            assertAccessDenied(new Diagnosis_Citation__c(Diagnosis__c = diagnosisId, Notice_Number__c = 'X'), 'Analyst creating a citation');
            Assert.isFalse(Schema.SObjectType.Draft_Action__c.isUpdateable(), 'No draft edit');
            Assert.isFalse(Schema.SObjectType.Refund_Rule__c.isUpdateable(), 'No rule edit');
            Assert.isFalse(Schema.SObjectType.Broker_Note__c.isUpdateable(), 'No note edit');
            assertAccessDenied(new Draft_Action__c(
                Id = draft.Id, Approval_Status__c = 'Approved', Approved_By__c = analyst.Id, Approved_On__c = System.now()
            ), 'Analyst approving');
            assertAccessDenied(new Refund_Rule__c(Id = rule.Id, Route__c = 'RESUBMIT'), 'Analyst editing a rule');
            assertAccessDenied(new Broker_Note__c(Id = note.Id, Raw_Text__c = 'Changed'), 'Analyst editing Raw_Text__c');
        }

        Assert.areEqual('Requested', [SELECT Approval_Status__c FROM Draft_Action__c WHERE Id = :draft.Id].Approval_Status__c);
        Assert.areEqual('Original text', [SELECT Raw_Text__c FROM Broker_Note__c WHERE Id = :note.Id].Raw_Text__c);
    }

    @IsTest
    static void ruleCsvConditionsParseAndUseKnownFacts() {
        Test.loadData(Refund_Rule__c.SObjectType, 'Refund_Rules');
        Set<String> factKeys = new Set<String>();
        for (Schema.PicklistEntry entry : Case_Fact__c.Fact_Key__c.getDescribe().getPicklistValues()) {
            factKeys.add(entry.getValue());
        }
        List<Refund_Rule__c> rules = [SELECT Rule_Key__c, Conditions__c, Required_Facts__c, Review_Status__c FROM Refund_Rule__c];
        Assert.areEqual(14, rules.size(), 'Every rule in the plan is in the CSV');

        for (Refund_Rule__c rule : rules) {
            Assert.areEqual('Draft', rule.Review_Status__c, rule.Rule_Key__c);
            Assert.isTrue(String.isNotBlank(rule.Conditions__c), rule.Rule_Key__c + ' has no conditions JSON');
            // Throws, and fails the test, on bad JSON
            for (Object item : (List<Object>) JSON.deserializeUntyped(rule.Conditions__c)) {
                Map<String, Object> condition = (Map<String, Object>) item;
                Assert.isTrue(factKeys.contains((String) condition.get('field')), rule.Rule_Key__c + ' field ' + condition.get('field'));
                Assert.areEqual('equals', (String) condition.get('operator'), rule.Rule_Key__c);
                Assert.isTrue(condition.get('value') instanceof String, rule.Rule_Key__c + ' value must be a string');
            }
            if (String.isNotBlank(rule.Required_Facts__c)) {
                for (String key : rule.Required_Facts__c.split(';')) {
                    Assert.isTrue(factKeys.contains(key.trim()), rule.Rule_Key__c + ' requires unknown fact ' + key);
                }
            }
        }
    }

    @IsTest
    static void rulesOnlyCiteNoticesAlreadyInForce() {
        Test.loadData(Refund_Rule__c.SObjectType, 'Refund_Rules');
        Test.loadData(Guidance_Notice__c.SObjectType, 'Guidance_Notices');
        Map<String, Guidance_Notice__c> notices = new Map<String, Guidance_Notice__c>();
        for (Guidance_Notice__c notice : [SELECT Notice_Number__c, Effective_From__c, Applies_To_Message__c FROM Guidance_Notice__c]) {
            Assert.isNotNull(notice.Effective_From__c, notice.Notice_Number__c + ' has no effective date');
            notices.put(notice.Notice_Number__c, notice);
        }
        for (Refund_Rule__c rule : [
            SELECT Rule_Key__c, Notice_Number__c, Effective_From__c, Error_Message__c FROM Refund_Rule__c WHERE Notice_Number__c != null
        ]) {
            for (String noticeNumber : rule.Notice_Number__c.split(';')) {
                Guidance_Notice__c notice = notices.get(noticeNumber);
                Assert.isNotNull(notice, rule.Rule_Key__c + ' cites an unknown notice');
                Assert.isTrue(notice.Effective_From__c <= rule.Effective_From__c, rule.Rule_Key__c + ' cites a later notice');
                Assert.isTrue(
                    notice.Applies_To_Message__c?.split(';').contains(rule.Error_Message__c) == true,
                    rule.Rule_Key__c + ' cites a notice for another message'
                );
            }
        }
        for (Refund_Rule__c rule : [
            SELECT Rule_Key__c, Notice_Number__c, Source_Quote__c FROM Refund_Rule__c WHERE Deadline_Basis__c != 'None'
        ]) {
            Assert.isTrue(
                String.isNotBlank(rule.Notice_Number__c) && String.isNotBlank(rule.Source_Quote__c),
                rule.Rule_Key__c + ' has a deadline without a quoted source'
            );
        }
    }
}
