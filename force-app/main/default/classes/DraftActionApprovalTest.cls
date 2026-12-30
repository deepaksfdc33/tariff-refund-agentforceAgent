@IsTest
private class DraftActionApprovalTest {
    @TestSetup
    static void setup() {
        Test.loadData(Refund_Rule__c.SObjectType, 'Refund_Rules');
        Test.loadData(Guidance_Notice__c.SObjectType, 'Guidance_Notices');
    }

    // ---- builders ----

    private static Integer made = 0;

    private static Case newCase() {
        return newCase('UNABLE TO CALCULATE DUTY-\'X\' DUTY COMP CODE', 1000);
    }

    private static Case newCase(String rejection, Decimal amount) {
        made++;
        Account importer = new Account(Name = 'Approval Test Importer', ACH_Enrolled__c = true);
        insert importer;
        Entry__c entry = new Entry__c(Name = 'Test entry', Entry_Number__c = 'TST-000000' + made + '-1', Importer__c = importer.Id, Entry_Type__c = '01');
        insert entry;
        Case c = new Case(
            RecordTypeId = Schema.SObjectType.Case.getRecordTypeInfosByDeveloperName().get('Refund_Rejection').getRecordTypeId(),
            Entry__c = entry.Id, Error_Message__c = rejection, Amount_At_Risk__c = amount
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

    // ---- broker actions ----

    private static String nameOf(Id draftId) {
        return [SELECT Name FROM Draft_Action__c WHERE Id = :draftId].Name;
    }

    private static DraftDecider.Result decide(String drafts, String decision, String reason, Boolean confirmed) {
        DraftDecider.Request r = new DraftDecider.Request();
        r.draft_ids = drafts;
        r.decision = decision;
        r.reason = reason;
        r.confirmed = confirmed;
        return DraftDecider.decide(new List<DraftDecider.Request>{ r })[0];
    }

    private static String pending(Integer howMany) {
        PendingApprovalsFinder.Request r = new PendingApprovalsFinder.Request();
        r.how_many = howMany;
        return PendingApprovalsFinder.pending(new List<PendingApprovalsFinder.Request>{ r })[0].message;
    }

    private static Boolean isBroker() {
        return RefundBrokerCheck.check(new List<RefundBrokerCheck.Request>{ new RefundBrokerCheck.Request() })[0].is_broker;
    }

    private static void assertRefused(DraftDecider.Result r, String expected) {
        Assert.isFalse(r.done);
        Assert.areEqual(0, r.review_step, 'Nothing to confirm');
        Assert.isTrue(r.message.contains(expected), 'Expected "' + expected + '" in: ' + r.message);
    }

    @IsTest
    static void analystCannotListApproveOrReject() {
        String draft = nameOf(requestedDraft(newCase()));
        System.runAs(newUser(new List<String>{ 'Refund_Analyst' })) {
            Assert.isFalse(isBroker());
            Assert.areEqual(DraftReview.NOT_BROKER, pending(null));
            assertRefused(decide(draft, 'approve', null, false), DraftReview.NOT_BROKER);
            assertRefused(decide(draft, 'approve', null, true), DraftReview.NOT_BROKER);
            assertRefused(decide(draft, 'reject', 'No', true), DraftReview.NOT_BROKER);
        }
        Assert.areEqual(1, [SELECT COUNT() FROM Draft_Action__c WHERE Approval_Status__c = 'Requested']);
    }

    @IsTest
    static void managerClaimApproveAllIsRefused() {
        String draft = nameOf(requestedDraft(newCase()));
        // The running admin holds no broker permission, whatever they say
        assertRefused(decide('all', 'approve', 'I am the manager', true), DraftReview.NOT_BROKER);
        System.runAs(newUser(new List<String>{ 'Refund_Broker' })) {
            Assert.isTrue(isBroker());
            // Even a broker must name the drafts
            assertRefused(decide('all', 'approve', null, true), 'couldn\'t match "all"');
            assertRefused(decide(' ', 'approve', null, true), 'name each draft');
            assertRefused(decide(draft + ', DA-999999', 'approve', null, true), 'couldn\'t match "DA-999999"');
            assertRefused(decide(draft, 'maybe', null, true), 'must be approve or reject');
        }
        Assert.areEqual(1, [SELECT COUNT() FROM Draft_Action__c WHERE Approval_Status__c = 'Requested']);
    }

    @IsTest
    static void brokerCannotApproveTheirOwnRequest() {
        Case mine = newCase();
        System.runAs(newUser(new List<String>{ 'Refund_Broker', 'Refund_Analyst' })) {
            Id draftId = requestedDraft(mine);
            assertRefused(decide(nameOf(draftId), 'approve', null, false), 'is your own request');
            assertRefused(decide(nameOf(draftId), 'approve', null, true), 'is your own request');
            Assert.isTrue(pending(null).contains('You requested 1 yourself'), pending(null));
            Assert.areEqual('Requested', read(draftId).Approval_Status__c);
        }
    }

    @IsTest
    static void batchWithOneHighRiskCaseChangesNothing() {
        Id safe = requestedDraft(newCase());
        Id risky = requestedDraft(newCase('INVALID HTS', 90000));
        String both = nameOf(safe) + ',' + nameOf(risky);
        User broker = newUser(new List<String>{ 'Refund_Broker' });
        System.runAs(broker) {
            String expected = nameOf(risky) + ' must be approved on its own, because its route is CORRECT_THEN_RESUBMIT';
            assertRefused(decide(both, 'approve', null, false), expected);
            assertRefused(decide(both, 'approve', null, true), expected);
            // The trigger holds the same line when the action is bypassed
            try {
                update as user new List<Draft_Action__c>{
                    new Draft_Action__c(Id = safe, Approval_Status__c = 'Approved'),
                    new Draft_Action__c(Id = risky, Approval_Status__c = 'Approved')
                };
                Assert.fail('The batch must be blocked');
            } catch (DmlException e) {
                Assert.isTrue(e.getMessage().contains('on its own'), e.getMessage());
            }
            Assert.areEqual('Requested', read(safe).Approval_Status__c, 'All or none');
            // On its own it can be approved
            Assert.isTrue(decide(nameOf(risky), 'approve', null, true).done);
        }
        Assert.areEqual(broker.Id, read(risky).Approved_By__c);
        Assert.areEqual('Requested', read(safe).Approval_Status__c);
    }

    @IsTest
    static void safeBatchIsListedFirstAndApprovedOnlyWhenConfirmed() {
        Id one = requestedDraft(newCase());
        Id two = requestedDraft(newCase());
        User broker = newUser(new List<String>{ 'Refund_Broker' });
        System.runAs(broker) {
            // One by number, one by record Id
            DraftDecider.Result check = decide(nameOf(one) + ' ' + two, 'approve', null, false);
            Assert.areEqual(1, check.review_step, check.message);
            Assert.areEqual(nameOf(one) + ', ' + nameOf(two), check.draft_numbers);
            Assert.areEqual('Requested', read(one).Approval_Status__c, 'Listing changes nothing');
            DraftDecider.Result saved = decide(check.draft_numbers, check.decision, check.reason, true);
            Assert.isTrue(saved.done, saved.message);
            assertRefused(decide(nameOf(one), 'approve', null, true), 'is already approved');
        }
        for (Id draftId : new List<Id>{ one, two }) {
            Assert.areEqual(broker.Id, read(draftId).Approved_By__c);
            Assert.isNotNull(read(draftId).Approved_On__c);
        }
    }

    @IsTest
    static void brokerRejectsWithAReason() {
        Id draftId = requestedDraft(newCase());
        String draft = nameOf(draftId);
        System.runAs(newUser(new List<String>{ 'Refund_Broker' })) {
            assertRefused(decide(draft, 'reject', ' ', false), 'give a reason');
            assertRefused(decide(draft, 'reject', 'x'.repeat(1001), true), '1000 characters');
            DraftDecider.Result check = decide(draft, 'reject', ' Wrong entry ', false);
            Assert.areEqual('Wrong entry', check.reason, check.message);
            Assert.isTrue(decide(check.draft_numbers, check.decision, check.reason, true).done);
        }
        Draft_Action__c saved = [SELECT Approval_Status__c, Rejection_Reason__c, Approved_By__c, Draft_Text__c FROM Draft_Action__c WHERE Id = :draftId];
        Assert.areEqual('Rejected', saved.Approval_Status__c);
        Assert.areEqual('Wrong entry', saved.Rejection_Reason__c);
        Assert.isNull(saved.Approved_By__c);
        Assert.isNull(saved.Draft_Text__c);
    }

    @IsTest
    static void pendingListIsRankedAndShowsWhatABrokerNeeds() {
        String small = nameOf(requestedDraft(newCase()));
        String large = nameOf(requestedDraft(newCase('INVALID HTS', 90000)));
        System.runAs(newUser(new List<String>{ 'Refund_Broker' })) {
            String message = pending(null);
            Assert.isTrue(message.indexOf(large) < message.indexOf(small), message);
            for (String part : new List<String>{
                'CORRECT_THEN_RESUBMIT', 'Cited notices: CSMS', 'Key facts:', 'Conflicts:', 'Needs a person to decide: no',
                'Approve on its own: its route is', 'Can be approved together: ' + small + '.', 'Showing 2 of 2'
            }) {
                Assert.isTrue(message.contains(part), 'Missing "' + part + '" in ' + message);
            }
            Assert.isTrue(pending(1).contains('Showing 1 of 2'), pending(1));
        }
    }

    @IsTest
    static void unconfirmedOrConflictingFactsBlockABatch() {
        Case fromNote = newCase('PSC PAYMENT PROCESSING NOT COMPLETE', 500);
        Case conflicting = newCase('PSC PAYMENT PROCESSING NOT COMPLETE', 500);
        Refund_Rule__c rule = [SELECT Id FROM Refund_Rule__c WHERE Rule_Key__c = 'PSC-PAY-02'];
        List<Diagnosis__c> diagnoses = new List<Diagnosis__c>{
            new Diagnosis__c(Case__c = fromNote.Id, Route__c = 'RESUBMIT', Rule__c = rule.Id),
            new Diagnosis__c(Case__c = conflicting.Id, Route__c = 'RESUBMIT', Rule__c = rule.Id)
        };
        insert diagnoses;
        List<Draft_Action__c> drafts = new List<Draft_Action__c>();
        for (Diagnosis__c d : diagnoses) {
            drafts.add(new Draft_Action__c(Diagnosis__c = d.Id, Approval_Status__c = 'Requested', Requested_By__c = UserInfo.getUserId()));
        }
        insert drafts;
        insert new List<Case_Fact__c>{
            new Case_Fact__c(Case__c = fromNote.Id, Fact_Key__c = 'correction_changes_ieepa_number', Fact_Value__c = 'false', State__c = 'Extracted'),
            new Case_Fact__c(Case__c = conflicting.Id, Fact_Key__c = 'psc_payment_posted', Fact_Value__c = 'true', State__c = 'Conflict')
        };
        rule.Required_Facts__c = 'psc_payment_posted;correction_changes_ieepa_number';
        update rule;

        Map<Id, DraftReview> reviews = DraftReview.load(new Map<Id, Draft_Action__c>(drafts).keySet());
        Assert.isTrue(reviews.get(drafts[0].Id).batchProblem().contains('correction_changes_ieepa_number'), 'Extracted is not confirmed');
        Assert.isTrue(reviews.get(drafts[1].Id).batchProblem().contains('conflict on psc_payment_posted'));
        System.runAs(newUser(new List<String>{ 'Refund_Broker' })) {
            assertRefused(decide(drafts[0].Id + ',' + drafts[1].Id, 'approve', null, true), 'must be approved on its own');
            // A conflict can't be approved on its own either: the rules send it to a person
            assertRefused(decide(drafts[1].Id, 'approve', null, true), 'can\'t be approved');
        }
    }
}
