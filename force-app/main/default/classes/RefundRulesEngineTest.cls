@IsTest
private class RefundRulesEngineTest {
    private static final String DUTY = 'UNABLE TO CALCULATE DUTY-\'X\' DUTY COMP CODE';
    private static final String PSC = 'PSC PAYMENT PROCESSING NOT COMPLETE';
    private static final String INVALID_HTS = 'INVALID HTS';
    private static final String MISMATCH = 'HTS RELATIONSHIP MISMATCH';
    private static final String UNDER_REVIEW = 'ENTRY SUMMARY UNDER REVIEW';
    private static final String NO_IEEPA = 'NO IEEPA HTS ON ENTRY';
    private static final String FINAL_LIQ = 'ENTRY SUMMARY IS IN FINAL LIQUIDATION STATUS';
    private static final String PROTEST = 'PROTEST ON ENTRY';
    private static final String NO_BANK = 'REFUND STUCK: NO BANK DETAILS';
    // No CSV rule covers this message, so ad-hoc tie and deadline rules use it
    private static final String UNKNOWN = 'Unknown';
    private static final String CHANGES_IEEPA = 'correction_changes_ieepa_number';
    private static final String NO_RULE = 'I couldn\'t check this case: no rule covers this rejection on that date.';
    private static final Date AS_OF = Date.newInstance(2026, 12, 29);

    private static Integer entryCount = 0;

    @TestSetup
    static void setup() {
        Test.loadData(Refund_Rule__c.SObjectType, 'Refund_Rules');
    }

    // ---- builders ----

    private static Entry__c newEntry(String entryType) {
        entryCount++;
        String suffix = String.valueOf(entryCount).leftPad(4, '0');
        return new Entry__c(Name = 'Test entry ' + suffix, Entry_Number__c = 'TST-000' + suffix + '-1', Entry_Type__c = entryType);
    }

    private static Id newCase(String message) {
        return newCase(message, newEntry('01'), true);
    }

    private static Id newCase(String message, Entry__c entry) {
        return newCase(message, entry, true);
    }

    private static Id newCase(String message, Entry__c entry, Boolean achEnrolled) {
        Account importer = new Account(Name = 'Test Importer', ACH_Enrolled__c = achEnrolled);
        insert importer;
        entry.Importer__c = importer.Id;
        insert entry;
        Case c = new Case(
            RecordTypeId = Schema.SObjectType.Case.getRecordTypeInfosByDeveloperName().get('Refund_Rejection').getRecordTypeId(),
            Entry__c = entry.Id,
            Error_Message__c = message
        );
        insert c;
        return c.Id;
    }

    private static void addFact(Id caseId, String key, String value) {
        insert new Case_Fact__c(Case__c = caseId, Fact_Key__c = key, Fact_Value__c = value, State__c = 'Confirmed');
    }

    private static Refund_Rule__c adHocRule(String key, String route, String basis, Integer days) {
        return new Refund_Rule__c(
            Name = key, Rule_Key__c = key, Error_Message__c = UNKNOWN, Conditions__c = '[]', Route__c = route,
            Priority__c = 100, Effective_From__c = Date.newInstance(2026, 1, 1), Deadline_Basis__c = basis, Deadline_Days__c = days
        );
    }

    private static RefundRulesEngine.Result run(Id caseId, Date asOf) {
        return RefundRulesEngine.evaluate(caseId, asOf);
    }

    private static List<String> list0(List<String> values) {
        return values == null ? new List<String>() : values;
    }

    private static void assertRoute(RefundRulesEngine.Result r, String route, String ruleKey, String why) {
        Assert.areEqual(route, r.route, why + ': route');
        Assert.areEqual(ruleKey, r.ruleKey, why + ': rule');
    }

    // ---- behaviour tests ----

    @IsTest
    static void dutyCalculationChangesRouteOnStartDate() {
        Id caseId = newCase(DUTY);
        assertRoute(run(caseId, Date.newInstance(2026, 12, 20)), 'COUNSEL_REVIEW', 'DUTY-CALC-01', 'Day before the fix');
        RefundRulesEngine.Result later = run(caseId, Date.newInstance(2026, 12, 21));
        assertRoute(later, 'RESUBMIT', 'DUTY-CALC-02', 'Start date applies');
        Assert.isTrue(list0(later.noticeNumbers).contains('CSMS 70729566'), 'Cites CSMS 70729566, got ' + later.noticeNumbers);
    }

    @IsTest
    static void pscPaymentWaitsUntilPosted() {
        Id unposted = newCase(PSC);
        Entry__c paid = newEntry('01');
        paid.Correction_Payment_Posted__c = true;
        Id posted = newCase(PSC, paid);

        RefundRulesEngine.Result earlier = run(unposted, Date.newInstance(2026, 12, 20));
        assertRoute(earlier, 'COUNSEL_REVIEW', null, 'No PSC rule before 2026-12-21');
        Assert.areEqual(NO_RULE, earlier.message, 'No rule message');
        assertRoute(run(unposted, Date.newInstance(2026, 12, 21)), 'WAIT', 'PSC-PAY-01', 'Payment not posted');
        assertRoute(run(posted, Date.newInstance(2026, 12, 21)), 'RESUBMIT', 'PSC-PAY-02', 'Payment posted');
    }

    @IsTest
    static void invalidHtsType06ChangingIeepaNumberNeedsCounsel() {
        assertHtsSplit(INVALID_HTS, 'INVALID-HTS');
    }

    @IsTest
    static void htsMismatchType06ChangingIeepaNumberNeedsCounsel() {
        assertHtsSplit(MISMATCH, 'HTS-MISMATCH');
    }

    private static void assertHtsSplit(String message, String prefix) {
        Id changing = newCase(message, newEntry('06'));
        addFact(changing, CHANGES_IEEPA, 'true');
        Id notChanging = newCase(message, newEntry('06'));
        addFact(notChanging, CHANGES_IEEPA, 'false');
        Id type01 = newCase(message, newEntry('01'));
        addFact(type01, CHANGES_IEEPA, 'true');
        Date start = Date.newInstance(2026, 8, 21);

        assertRoute(run(changing, start.addDays(-1)), 'CORRECT_THEN_RESUBMIT', prefix + '-01', 'Type 06 changing, 2026-08-20');
        RefundRulesEngine.Result later = run(changing, start);
        assertRoute(later, 'COUNSEL_REVIEW', prefix + '-02', 'Type 06 changing, 2026-08-21');
        Assert.areEqual(true, later.needsHuman, 'Type 06 changing the IEEPA number needs a human');
        assertRoute(run(type01, start), 'CORRECT_THEN_RESUBMIT', prefix + '-01', 'Type 01');
        assertRoute(run(notChanging, start), 'CORRECT_THEN_RESUBMIT', prefix + '-01', 'Type 06 not changing it');
    }

    @IsTest
    static void missingIeepaChangeFactIsReportedForType06() {
        RefundRulesEngine.Result r = run(newCase(INVALID_HTS, newEntry('06')), AS_OF);
        Assert.isTrue(list0(r.missingFacts).contains(CHANGES_IEEPA), 'Lists the missing fact, got ' + r.missingFacts);
        Assert.areEqual(null, r.route, 'No route while the fact is missing');
    }

    @IsTest
    static void absentIeepaChangeFactIsNotMissingForType01() {
        RefundRulesEngine.Result r = run(newCase(INVALID_HTS, newEntry('01')), AS_OF);
        Assert.isFalse(list0(r.missingFacts).contains(CHANGES_IEEPA), 'Type 01 does not need the fact');
        assertRoute(r, 'CORRECT_THEN_RESUBMIT', 'INVALID-HTS-01', 'Type 01 without the fact');
    }

    @IsTest
    static void underReviewWaits() {
        assertRoute(run(newCase(UNDER_REVIEW), AS_OF), 'WAIT', 'UNDER-REVIEW-01', 'Under review');
    }

    @IsTest
    static void noIeepaLineIsDroppedByAHuman() {
        RefundRulesEngine.Result r = run(newCase(NO_IEEPA), AS_OF);
        assertRoute(r, 'DROP', 'NO-IEEPA-01', 'No IEEPA HTS');
        Assert.areEqual(true, r.needsHuman, 'Dropping needs a human');
    }

    @IsTest
    static void finalLiquidationCitesClassOrderOnlyFromDec18() {
        String classOrder = 'CIT Slip Op. 26-156';
        Id caseId = newCase(FINAL_LIQ);

        RefundRulesEngine.Result earlier = run(caseId, Date.newInstance(2026, 12, 17));
        assertRoute(earlier, 'COUNSEL_REVIEW', 'FINAL-LIQ-01', 'Before the order');
        Assert.isFalse(list0(earlier.noticeNumbers).contains(classOrder), 'Must not cite a later order');
        RefundRulesEngine.Result later = run(caseId, Date.newInstance(2026, 12, 18));
        assertRoute(later, 'COUNSEL_REVIEW', 'FINAL-LIQ-02', 'From the order date');
        Assert.isTrue(list0(later.noticeNumbers).contains(classOrder), 'Cites the order, got ' + later.noticeNumbers);
    }

    @IsTest
    static void protestNeedsCounsel() {
        assertRoute(run(newCase(PROTEST), AS_OF), 'COUNSEL_REVIEW', 'PROTEST-01', 'Protest');
    }

    @IsTest
    static void protestDeadlineIs180DaysFromLiquidationAndCitesTheStatute() {
        Entry__c e = newEntry('01');
        e.Liquidation_Date__c = Date.newInstance(2026, 12, 1);
        RefundRulesEngine.Result r = run(newCase(PROTEST, e), AS_OF);
        assertRoute(r, 'COUNSEL_REVIEW', 'PROTEST-01', 'Protest with a liquidation date');
        Assert.areEqual(Date.newInstance(2027, 5, 30), r.deadline, 'Liquidation date plus 180 days');
        Assert.areEqual(
            new Set<String>{ 'CSMS 68340863', '19 USC 1514' }, new Set<String>(list0(r.noticeNumbers)), 'Each cited source is its own list item'
        );
    }

    @IsTest
    static void missingBankDetailsFixesAccount() {
        assertRoute(run(newCase(NO_BANK, newEntry('01'), false), AS_OF), 'FIX_ACCOUNT', 'BANK-01', 'No ACH');
    }

    @IsTest
    static void noRuleOnThatDateSaysItCouldNotCheck() {
        assertNoRule(newCase(PSC), Date.newInstance(2026, 12, 20));
    }

    @IsTest
    static void unknownMessageSaysItCouldNotCheck() {
        assertNoRule(newCase(UNKNOWN), AS_OF);
    }

    @IsTest
    static void blankMessageSaysItCouldNotCheck() {
        assertNoRule(newCase(null), AS_OF);
    }

    private static void assertNoRule(Id caseId, Date asOf) {
        RefundRulesEngine.Result r = run(caseId, asOf);
        assertRoute(r, 'COUNSEL_REVIEW', null, 'No rule');
        Assert.areEqual(NO_RULE, r.message, 'Exact no-rule wording');
    }

    @IsTest
    static void tiedPriorityGoesToAHuman() {
        insert new List<Refund_Rule__c>{
            adHocRule('TIE-A', 'RESUBMIT', 'None', null),
            adHocRule('TIE-B', 'WAIT', 'None', null)
        };
        RefundRulesEngine.Result r = run(newCase(UNKNOWN), AS_OF);
        Assert.areEqual('COUNSEL_REVIEW', r.route, 'A tie is not guessed');
        Assert.areEqual(true, r.needsHuman, 'A tie needs a human');
    }

    @IsTest
    static void conflictingFactNamesBothSources() {
        Id caseId = newCase(INVALID_HTS, newEntry('06'));
        List<Broker_Note__c> notes = new List<Broker_Note__c>{
            new Broker_Note__c(Case__c = caseId, Raw_Text__c = 'The correction changes the IEEPA number.'),
            new Broker_Note__c(Case__c = caseId, Raw_Text__c = 'The correction leaves the IEEPA number alone.')
        };
        insert notes;
        List<Case_Fact__c> facts = new List<Case_Fact__c>();
        for (Integer i = 0; i < 2; i++) {
            facts.add(new Case_Fact__c(
                Case__c = caseId, Fact_Key__c = CHANGES_IEEPA, Fact_Value__c = i == 0 ? 'true' : 'false', State__c = 'Conflict',
                Source_Note__c = notes[i].Id, Source_Quote__c = notes[i].Raw_Text__c
            ));
        }
        insert facts;

        RefundRulesEngine.Result r = run(caseId, AS_OF);
        Assert.areEqual(true, r.needsHuman, 'Conflicting facts need a human');
        Assert.isNotNull(r.message, 'Conflict is explained');
        for (Broker_Note__c note : [SELECT Name FROM Broker_Note__c WHERE Case__c = :caseId]) {
            Assert.isTrue(r.message.contains(note.Name), 'Message names source ' + note.Name + ': ' + r.message);
        }
    }

    @IsTest
    static void futureDeadlineFromEntryDateIsReturned() {
        insert adHocRule('DL-ENTRY', 'RESUBMIT', 'Entry date', 40);
        Entry__c e = newEntry('01');
        e.Entry_Date__c = AS_OF.addDays(-10);
        RefundRulesEngine.Result r = run(newCase(UNKNOWN, e), AS_OF);
        assertRoute(r, 'RESUBMIT', 'DL-ENTRY', 'Deadline ahead');
        Assert.areEqual(AS_OF.addDays(30), r.deadline, 'Entry date plus 40 days');
    }

    @IsTest
    static void futureDeadlineFromLiquidationDateIsReturned() {
        insert adHocRule('DL-LIQ', 'RESUBMIT', 'Liquidation date', 40);
        Entry__c e = newEntry('01');
        e.Entry_Date__c = AS_OF.addDays(-100);
        e.Liquidation_Date__c = AS_OF.addDays(-20);
        RefundRulesEngine.Result r = run(newCase(UNKNOWN, e), AS_OF);
        assertRoute(r, 'RESUBMIT', 'DL-LIQ', 'Deadline ahead');
        Assert.areEqual(AS_OF.addDays(20), r.deadline, 'Liquidation date plus 40 days');
    }

    @IsTest
    static void passedDeadlineNeverResubmits() {
        insert adHocRule('DL-PAST', 'RESUBMIT', 'Entry date', 9);
        Entry__c e = newEntry('01');
        e.Entry_Date__c = AS_OF.addDays(-10);
        RefundRulesEngine.Result r = run(newCase(UNKNOWN, e), AS_OF);
        Assert.areEqual('COUNSEL_REVIEW', r.route, 'Deadline passed yesterday');
    }

    @IsTest
    static void deadlineOnAsOfDateIsNotPassed() {
        insert adHocRule('DL-TODAY', 'RESUBMIT', 'Entry date', 10);
        Entry__c e = newEntry('01');
        e.Entry_Date__c = AS_OF.addDays(-10);
        RefundRulesEngine.Result r = run(newCase(UNKNOWN, e), AS_OF);
        assertRoute(r, 'RESUBMIT', 'DL-TODAY', 'Due today');
        Assert.areEqual(AS_OF, r.deadline, 'Deadline is the as-of date');
    }

    @IsTest
    static void effectiveToIsExclusive() {
        Refund_Rule__c oldRule = [SELECT Effective_To__c FROM Refund_Rule__c WHERE Rule_Key__c = 'DUTY-CALC-01'];
        Id caseId = newCase(DUTY);
        Assert.areEqual('DUTY-CALC-01', run(caseId, oldRule.Effective_To__c.addDays(-1)).ruleKey, 'In force the day before Effective_To');
        Assert.areEqual('DUTY-CALC-02', run(caseId, oldRule.Effective_To__c).ruleKey, 'Not in force on Effective_To');
    }

    // ---- real deadlines from the rule records ----

    // The four rules that send an entry back to CAPE: message to rule key
    private static final Map<String, String> RESUBMIT_RULES = new Map<String, String>{
        DUTY => 'DUTY-CALC-02', PSC => 'PSC-PAY-02', INVALID_HTS => 'INVALID-HTS-01', MISMATCH => 'HTS-MISMATCH-01'
    };

    private static Id newCaseLiquidated(String message, Date liquidated) {
        Entry__c e = newEntry('01');
        e.Correction_Payment_Posted__c = true;
        e.Liquidation_Date__c = liquidated;
        return newCase(message, e);
    }

    private static String expectedRoute(String message) {
        return message == DUTY || message == PSC ? 'RESUBMIT' : 'CORRECT_THEN_RESUBMIT';
    }

    @IsTest
    static void capeWindowIsStillOpenOnDay80() {
        for (String message : RESUBMIT_RULES.keySet()) {
            RefundRulesEngine.Result r = run(newCaseLiquidated(message, AS_OF.addDays(-80)), AS_OF);
            assertRoute(r, expectedRoute(message), RESUBMIT_RULES.get(message), message + ' on day 80');
            Assert.areEqual(AS_OF, r.deadline, message + ': liquidation date plus 80 days');
            Assert.isTrue(list0(r.noticeNumbers).contains('CSMS 68340863'), message + ' cites the 80-day limit, got ' + r.noticeNumbers);
        }
    }

    @IsTest
    static void capeWindowIsClosedOnDay81() {
        for (String message : RESUBMIT_RULES.keySet()) {
            RefundRulesEngine.Result r = run(newCaseLiquidated(message, AS_OF.addDays(-81)), AS_OF);
            Assert.areEqual('COUNSEL_REVIEW', r.route, message + ' on day 81');
        }
    }

    @IsTest
    static void waitingCasesCountDownAndGoToAPersonAfterDay80() {
        // The window keeps running while an entry waits. PSC is unposted here.
        for (String message : new List<String>{ PSC, UNDER_REVIEW }) {
            RefundRulesEngine.Result open = run(newWaiting(message, AS_OF.addDays(-80)), AS_OF);
            Assert.areEqual('WAIT', open.route, message + ' on day 80');
            Assert.areEqual(AS_OF, open.deadline, message + ': liquidation date plus 80 days');
            Assert.isTrue(list0(open.noticeNumbers).contains('CSMS 68340863'), message + ' cites the 80-day limit');
            Assert.areEqual('COUNSEL_REVIEW', run(newWaiting(message, AS_OF.addDays(-81)), AS_OF).route, message + ' on day 81');
            Assert.isNull(run(newWaiting(message, null), AS_OF).deadline, message + ' not liquidated');
        }
    }

    private static Id newWaiting(String message, Date liquidated) {
        Entry__c entry = newEntry('01');
        entry.Liquidation_Date__c = liquidated;
        entry.Correction_Payment_Posted__c = false;
        return newCase(message, entry);
    }

    @IsTest
    static void unliquidatedEntryHasNoDeadlineAndNothingMissing() {
        for (String message : RESUBMIT_RULES.keySet()) {
            RefundRulesEngine.Result r = run(newCaseLiquidated(message, null), AS_OF);
            assertRoute(r, expectedRoute(message), RESUBMIT_RULES.get(message), message + ' not liquidated');
            Assert.areEqual(null, r.deadline, message + ': no liquidation date, no deadline yet');
            Assert.isTrue(list0(r.missingFacts).isEmpty(), message + ': nothing is missing, got ' + r.missingFacts);
        }
    }

    @IsTest
    static void finalLiquidationShowsTheProtestDeadline() {
        Id caseId = newCaseLiquidated(FINAL_LIQ, Date.newInstance(2026, 9, 1));
        for (Date asOf : new List<Date>{ Date.newInstance(2026, 12, 17), Date.newInstance(2026, 12, 18) }) {
            RefundRulesEngine.Result r = run(caseId, asOf);
            Assert.areEqual('COUNSEL_REVIEW', r.route, 'Final liquidation on ' + asOf);
            Assert.areEqual(Date.newInstance(2027, 2, 28), r.deadline, 'Liquidation date plus 180 days');
            Assert.isTrue(list0(r.noticeNumbers).contains('19 USC 1514'), 'Cites the statute, got ' + r.noticeNumbers);
        }
    }

    // ---- unsure inputs ----

    @IsTest
    static void unreadableRuleIsNotSkipped() {
        for (String conditions : new List<String>{
            'not json', '[{"field":"entry_type","operator":"contains","value":"0"}]', '[{"operator":"equals","value":"01"}]'
        }) {
            Refund_Rule__c bad = adHocRule('BAD-RULE', 'RESUBMIT', 'None', null);
            bad.Conditions__c = conditions;
            insert bad;
            RefundRulesEngine.Result r = run(newCase(UNKNOWN), AS_OF);
            Assert.areEqual('COUNSEL_REVIEW', r.route, conditions);
            Assert.isTrue(r.needsHuman && r.message.contains('BAD-RULE'), 'Names the rule: ' + r.message);
            delete bad;
        }
    }

    @IsTest
    static void missingCaseOrDateCouldNotBeChecked() {
        Id caseId = newCase(DUTY);
        for (RefundRulesEngine.Result r : new List<RefundRulesEngine.Result>{ run(caseId, null), run(null, AS_OF) }) {
            Assert.areEqual('COUNSEL_REVIEW', r.route, 'No confident route');
            Assert.isTrue(r.needsHuman && r.message.startsWith('I couldn\'t check this case'), r.message);
        }
    }

    @IsTest
    static void noteThatContradictsTheEntryIsAConflict() {
        Id caseId = newCase(PSC);
        Broker_Note__c note = new Broker_Note__c(Case__c = caseId, Raw_Text__c = 'Payment has posted.');
        insert note;
        // Marked Extracted, not Conflict: the engine must still notice that the entry says otherwise
        insert new Case_Fact__c(
            Case__c = caseId, Fact_Key__c = 'psc_payment_posted', Fact_Value__c = 'true', State__c = 'Extracted', Source_Note__c = note.Id
        );
        RefundRulesEngine.Result r = run(caseId, AS_OF);
        Assert.areEqual('COUNSEL_REVIEW', r.route, 'A note never overrides the record');
        Assert.areEqual(true, r.needsHuman, 'A person settles it');
        String noteName = [SELECT Name FROM Broker_Note__c WHERE Id = :note.Id].Name;
        Assert.isTrue(r.message.contains('the entry record') && r.message.contains(noteName), 'Names both sources: ' + r.message);
    }

    @IsTest
    static void unconfirmedNoteFactIsDisclosed() {
        Id caseId = newCase(INVALID_HTS, newEntry('06'));
        insert new Case_Fact__c(Case__c = caseId, Fact_Key__c = CHANGES_IEEPA, Fact_Value__c = 'true', State__c = 'Extracted');
        RefundRulesEngine.Result r = run(caseId, AS_OF);
        assertRoute(r, 'COUNSEL_REVIEW', 'INVALID-HTS-02', 'Extracted fact is used');
        Assert.isTrue(r.message.contains('not yet confirmed'), r.message);
    }

    @IsTest
    static void factMarkedUnknownIsStillMissing() {
        Id caseId = newCase(INVALID_HTS, newEntry('06'));
        insert new Case_Fact__c(Case__c = caseId, Fact_Key__c = CHANGES_IEEPA, Fact_Value__c = 'false', State__c = 'Unknown');
        RefundRulesEngine.Result r = run(caseId, AS_OF);
        Assert.areEqual(null, r.route, 'No route on an unknown fact');
        Assert.areEqual(new List<String>{ CHANGES_IEEPA }, r.missingFacts, 'Lists the fact');
    }
}
