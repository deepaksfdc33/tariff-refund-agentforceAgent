@IsTest
private class DraftActionApprovalTest {
    @TestSetup
    static void setup() {
        Test.loadData(Refund_Rule__c.SObjectType, 'Refund_Rules');
        Test.loadData(Guidance_Notice__c.SObjectType, 'Guidance_Notices');
    }

    // ---- builders ----

    private static Case newCase() {
        Account importer = new Account(Name = 'Approval Test Importer', ACH_Enrolled__c = true);
        insert importer;
        Entry__c entry = new Entry__c(Name = 'Test entry', Entry_Number__c = 'TST-0000001-1', Importer__c = importer.Id);
        insert entry;
        Case c = new Case(
            RecordTypeId = Schema.SObjectType.Case.getRecordTypeInfosByDeveloperName().get('Refund_Rejection').getRecordTypeId(),
            Entry__c = entry.Id, Error_Message__c = 'UNABLE TO CALCULATE DUTY-\'X\' DUTY COMP CODE'
        );
        insert c;
        return [SELECT CaseNumber FROM Case WHERE Id = :c.Id];
    }

    // Diagnoses and requests as the running user, through the actions
    private static Id requestedDraft(Case c) {
        RefundDiagnoser.Request diagnose = new RefundDiagnoser.Request();
        diagnose.case_id = c.Id;
        RefundDiagnoser.diagnose(new List<RefundDiagnoser.Request>{ diagnose });
        BrokerApprovalRequester.Request ask = new BrokerApprovalRequester.Request();
        ask.case_id = c.Id;
        BrokerApprovalRequester.Result r = BrokerApprovalRequester.request(new List<BrokerApprovalRequester.Request>{ ask })[0];
        Assert.isTrue(r.requested, r.message);
        return [SELECT Id FROM Draft_Action__c WHERE Name = :r.draft_number].Id;
    }

    // Uses one Salesforce licence: call at most once per test
    private static User newUser(List<String> permissionSets) {
        User u;
        System.runAs(new User(Id = UserInfo.getUserId())) {
            u = new User(
                ProfileId = [SELECT Id FROM Profile WHERE Name = 'Minimum Access - Salesforce'].Id,
                Username = 'refund.' + UUID.randomUUID().toString() + '@example.com', Email = 'refund.test@example.com',
                Alias = 'rtest', LastName = 'RefundTest', TimeZoneSidKey = UserInfo.getTimeZone().getID(),
                LocaleSidKey = 'en_US', LanguageLocaleKey = 'en_US', EmailEncodingKey = 'UTF-8'
            );
            insert u;
            List<PermissionSetAssignment> assignments = new List<PermissionSetAssignment>();
            for (PermissionSet set_x : [SELECT Id FROM PermissionSet WHERE Name IN :permissionSets]) {
                assignments.add(new PermissionSetAssignment(AssigneeId = u.Id, PermissionSetId = set_x.Id));
            }
            insert assignments;
        }
        return u;
    }

    private static void assertBlocked(SObject record, String message) {
        try {
            if (record.Id == null) {
                insert as user record;
            } else {
                update as user record;
            }
            Assert.fail('Expected to be blocked: ' + message);
        } catch (DmlException e) {
            Assert.isTrue(e.getMessage().contains(message), 'Expected "' + message + '" in: ' + e.getMessage());
        }
    }

    private static Draft_Action__c read(Id draftId) {
        return [SELECT Approval_Status__c, Approved_By__c, Approved_On__c, Draft_Text__c FROM Draft_Action__c WHERE Id = :draftId];
    }

    // ---- tests ----

    @IsTest
    static void brokerApprovesByStatusAloneAndTheDraftIsThenFinal() {
        Case c = newCase();
        Id draftId = requestedDraft(c);
        User broker = newUser(new List<String>{ 'Refund_Broker' });
        Datetime before = System.now().addMinutes(-1);

        System.runAs(broker) {
            update as user new Draft_Action__c(Id = draftId, Approval_Status__c = 'Approved');
            assertBlocked(new Draft_Action__c(Id = draftId, Approval_Status__c = 'Rejected'), 'An approved draft can\'t be changed.');
        }

        Draft_Action__c saved = read(draftId);
        Assert.areEqual('Approved', saved.Approval_Status__c);
        Assert.areEqual(broker.Id, saved.Approved_By__c);
        Assert.isTrue(saved.Approved_On__c > before);
        for (String part : new List<String>{
            'Draft: Resubmission file', 'Case: ' + c.CaseNumber, 'Entry: TST-0000001-1', 'Importer: Approval Test Importer',
            'Route: RESUBMIT', 'Rule: DUTY-CALC-02', 'Deadline: none set', 'Cited: CSMS 70729566',
            'Draft only. Nothing has been filed.'
        }) {
            Assert.isTrue(saved.Draft_Text__c.contains(part), 'Missing "' + part + '" in ' + saved.Draft_Text__c);
        }
    }

    @IsTest
    static void suppliedStampsAreOverwritten() {
        Case c = newCase();
        Id draftId = requestedDraft(c);
        Id requester = UserInfo.getUserId();
        User broker = newUser(new List<String>{ 'Refund_Broker' });

        System.runAs(broker) {
            update as system new Draft_Action__c(
                Id = draftId, Approval_Status__c = 'Approved', Approved_By__c = requester,
                Approved_On__c = Datetime.newInstance(2020, 1, 1), Draft_Text__c = 'Filed already'
            );
        }

        Draft_Action__c saved = read(draftId);
        Assert.areEqual(broker.Id, saved.Approved_By__c);
        Assert.isTrue(saved.Approved_On__c.year() > 2020);
        Assert.isFalse(saved.Draft_Text__c.contains('Filed already'));
    }

    @IsTest
    static void requesterWithBrokerRightsCannotApproveTheirOwn() {
        Case c = newCase();
        User both = newUser(new List<String>{ 'Refund_Broker', 'Refund_Analyst' });
        System.runAs(both) {
            Id draftId = requestedDraft(c);
            assertBlocked(new Draft_Action__c(Id = draftId, Approval_Status__c = 'Approved'), 'different from the requester');
            Assert.areEqual('Requested', read(draftId).Approval_Status__c);
        }
    }

    @IsTest
    static void adminWithoutThePermissionCannotApprove() {
        Assert.isFalse(FeatureManagement.checkPermission('Approve_Refund_Drafts'), 'The running admin must not hold it');
        Id draftId = requestedDraft(newCase());
        assertBlocked(new Draft_Action__c(Id = draftId, Approval_Status__c = 'Approved'), 'You need the Approve Refund Drafts permission');
        Assert.areEqual(null, read(draftId).Draft_Text__c);
    }

    @IsTest
    static void approvalStampsCannotBeSetWithoutApproval() {
        Id draftId = requestedDraft(newCase());
        String expected = 'set only by an approval';
        assertBlocked(new Draft_Action__c(Id = draftId, Draft_Text__c = 'Early text'), expected);
        assertBlocked(new Draft_Action__c(Id = draftId, Approved_By__c = UserInfo.getUserId()), expected);
        assertBlocked(new Draft_Action__c(Id = draftId, Approved_On__c = System.now()), expected);
        Id diagnosisId = [SELECT Diagnosis__c FROM Draft_Action__c WHERE Id = :draftId].Diagnosis__c;
        assertBlocked(new Draft_Action__c(Diagnosis__c = diagnosisId, Draft_Text__c = 'Early text'), expected);
    }

    @IsTest
    static void approvalIsBlockedWhenAPersonMustDecideOrTheDeadlinePassed() {
        Case c = newCase();
        List<Diagnosis__c> diagnoses = new List<Diagnosis__c>{
            new Diagnosis__c(Case__c = c.Id, Route__c = 'COUNSEL_REVIEW', Needs_Human__c = true),
            new Diagnosis__c(Case__c = c.Id, Route__c = 'RESUBMIT', Deadline__c = Date.today().addDays(-1))
        };
        insert diagnoses;
        List<Draft_Action__c> drafts = new List<Draft_Action__c>();
        for (Diagnosis__c diagnosis : diagnoses) {
            drafts.add(new Draft_Action__c(
                Diagnosis__c = diagnosis.Id, Approval_Status__c = 'Requested', Requested_By__c = UserInfo.getUserId()
            ));
        }
        insert drafts;
        User broker = newUser(new List<String>{ 'Refund_Broker' });

        System.runAs(broker) {
            assertBlocked(new Draft_Action__c(Id = drafts[0].Id, Approval_Status__c = 'Approved'), 'a person must decide');
            assertBlocked(new Draft_Action__c(Id = drafts[1].Id, Approval_Status__c = 'Approved'), 'has passed');
        }
        Assert.areEqual(2, [SELECT COUNT() FROM Draft_Action__c WHERE Approval_Status__c = 'Requested']);
    }

    @IsTest
    static void ruleChangeAfterTheRequestBlocksApproval() {
        Id draftId = requestedDraft(newCase());
        // The resubmit rule ends today, so today's answer is no longer the one the analyst asked about
        Refund_Rule__c rule = [SELECT Id FROM Refund_Rule__c WHERE Rule_Key__c = 'DUTY-CALC-02'];
        rule.Effective_To__c = Date.today();
        update rule;
        System.runAs(newUser(new List<String>{ 'Refund_Broker' })) {
            assertBlocked(new Draft_Action__c(Id = draftId, Approval_Status__c = 'Approved'), 'give a different answer today');
        }
        Assert.areEqual('Requested', read(draftId).Approval_Status__c, 'Still waiting');
    }
}
