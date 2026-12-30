/** What a broker needs to know about drafts, and whether they may be approved together. Used by the broker actions and the trigger. */
public with sharing class DraftReview {
    public static final String NOT_BROKER = 'Only a broker with the Refund Broker permission set can review approvals. Nothing was changed.';

    public Draft_Action__c draft;
    public Integer notes = 0;
    public List<String> keyFacts = new List<String>();
    public List<String> conflicts = new List<String>();
    public List<String> unconfirmed = new List<String>();
    public List<String> citations = new List<String>();

    /** Only the Refund_Broker permission set carries this permission. Checked again on every call. */
    public static Boolean isBroker() {
        return FeatureManagement.checkPermission('Approve_Refund_Drafts');
    }

    /** Why this draft can't be approved together with others, or null when it can. */
    public String batchProblem() {
        if (draft.Diagnosis__r.Route__c != 'RESUBMIT') {
            return 'its route is ' + draft.Diagnosis__r.Route__c;
        }
        if (!conflicts.isEmpty()) {
            return 'sources conflict on ' + String.join(conflicts, ', ');
        }
        if (!unconfirmed.isEmpty()) {
            return 'not confirmed: ' + String.join(unconfirmed, ', ');
        }
        // Without its rule there is no way to tell which facts were required
        return draft.Diagnosis__r.Rule__c == null ? 'its rule is not recorded' : null;
    }

    /** Why nobody can approve this draft today, or null. Runs the rules again. */
    public String approvalProblem() {
        RefundRulesEngine.Result today = RefundRulesEngine.evaluate(draft.Diagnosis__r.Case__c, Date.today());
        if (draft.Diagnosis__r.Needs_Human__c || today.needsHuman) {
            return 'a person must decide this case. ' + today.message;
        }
        return today.route == draft.Diagnosis__r.Route__c ? null
            : 'the rules give a different answer today than when approval was requested';
    }

    public String title() {
        Case c = draft.Diagnosis__r.Case__r;
        return draft.Name + ' | case ' + c.CaseNumber + ' | ' + RefundCaseFinder.importerName(c) + ' | ' + draft.Diagnosis__r.Route__c
            + ' | ' + RefundCaseFinder.money(c.Amount_At_Risk__c);
    }

    public static Map<Id, DraftReview> load(Set<Id> draftIds) {
        Map<Id, DraftReview> reviews = new Map<Id, DraftReview>();
        Map<Id, List<DraftReview>> byCase = new Map<Id, List<DraftReview>>();
        for (Draft_Action__c draft : [
            SELECT Name, Approval_Status__c, Requested_By__c, Requested_By__r.Name, Diagnosis__c, Diagnosis__r.Case__c,
                Diagnosis__r.Route__c, Diagnosis__r.Needs_Human__c, Diagnosis__r.Deadline__c, Diagnosis__r.Rule__c,
                Diagnosis__r.Rule__r.Conditions__c, Diagnosis__r.Rule__r.Required_Facts__c, Diagnosis__r.Case__r.CaseNumber,
                Diagnosis__r.Case__r.Amount_At_Risk__c, Diagnosis__r.Case__r.Error_Message__c,
                Diagnosis__r.Case__r.Entry__r.Entry_Type__c, Diagnosis__r.Case__r.Entry__r.Correction_Payment_Posted__c,
                Diagnosis__r.Case__r.Entry__r.Has_Open_Protest__c, Diagnosis__r.Case__r.Entry__r.Importer__r.ACH_Enrolled__c,
                Diagnosis__r.Case__r.Entry__r.Importer__r.Name
            FROM Draft_Action__c
            WHERE Id IN :draftIds
        ]) {
            DraftReview review = new DraftReview();
            review.draft = draft;
            reviews.put(draft.Id, review);
            Id caseId = draft.Diagnosis__r.Case__c;
            if (!byCase.containsKey(caseId)) {
                byCase.put(caseId, new List<DraftReview>());
            }
            byCase.get(caseId).add(review);
        }

        Map<Id, List<Case_Fact__c>> facts = new Map<Id, List<Case_Fact__c>>();
        for (Case_Fact__c fact : [
            SELECT Name, Case__c, Fact_Key__c, Fact_Value__c, State__c, Source_Note__r.Name FROM Case_Fact__c
            WHERE Case__c IN :byCase.keySet() ORDER BY Name
        ]) {
            if (!facts.containsKey(fact.Case__c)) {
                facts.put(fact.Case__c, new List<Case_Fact__c>());
            }
            facts.get(fact.Case__c).add(fact);
        }
        for (AggregateResult row : [
            SELECT Case__c caseId, COUNT(Id) total FROM Broker_Note__c WHERE Case__c IN :byCase.keySet() GROUP BY Case__c
        ]) {
            for (DraftReview review : byCase.get((Id) row.get('caseId'))) {
                review.notes = (Integer) row.get('total');
            }
        }
        Map<Id, List<String>> cited = new Map<Id, List<String>>();
        Set<Id> diagnosisIds = new Set<Id>();
        for (DraftReview review : reviews.values()) {
            cited.put(review.draft.Diagnosis__c, review.citations);
            diagnosisIds.add(review.draft.Diagnosis__c);
        }
        for (Diagnosis_Citation__c citation : [
            SELECT Diagnosis__c, Notice_Number__c FROM Diagnosis_Citation__c WHERE Diagnosis__c IN :diagnosisIds ORDER BY Name
        ]) {
            cited.get(citation.Diagnosis__c).add(citation.Notice_Number__c);
        }
        for (DraftReview review : reviews.values()) {
            Id caseId = review.draft.Diagnosis__r.Case__c;
            review.weighFacts(facts.containsKey(caseId) ? facts.get(caseId) : new List<Case_Fact__c>());
        }
        return reviews;
    }

    /** Sorts the facts into key facts, conflicts and required facts nobody has confirmed. */
    private void weighFacts(List<Case_Fact__c> recorded) {
        Map<String, String> onRecord = recordValues();
        Set<String> confirmed = new Set<String>();
        Set<String> conflicting = new Set<String>();
        for (Case_Fact__c fact : recorded) {
            String key = fact.Fact_Key__c;
            keyFacts.add(key + ' = ' + fact.Fact_Value__c + ' (' + fact.State__c
                + (fact.Source_Note__r?.Name == null ? '' : ', broker note ' + fact.Source_Note__r.Name) + ')');
            Boolean differs = onRecord.get(key) != null && fact.State__c != 'Unknown'
                && !onRecord.get(key).equalsIgnoreCase(fact.Fact_Value__c);
            if (fact.State__c == 'Conflict' || differs) {
                conflicting.add(key);
            } else if (fact.State__c == 'Confirmed') {
                confirmed.add(key);
            }
        }
        conflicts.addAll(conflicting);
        for (String key : requiredFacts()) {
            if (onRecord.get(key) != null) {
                keyFacts.add(key + ' = ' + onRecord.get(key) + ' (on record)');
            } else if (!confirmed.contains(key)) {
                unconfirmed.add(key);
            }
        }
    }

    private Map<String, String> recordValues() {
        Entry__c entry = draft.Diagnosis__r.Case__r.Entry__r;
        Map<String, String> values = new Map<String, String>();
        if (entry != null) {
            values.put('entry_type', entry.Entry_Type__c);
            values.put('psc_payment_posted', String.valueOf(entry.Correction_Payment_Posted__c));
            values.put('has_open_protest', String.valueOf(entry.Has_Open_Protest__c));
            values.put('ach_enrolled', String.valueOf(entry.Importer__r.ACH_Enrolled__c));
        }
        return values;
    }

    /** Facts the rule lists as required, and every fact its conditions test. */
    private Set<String> requiredFacts() {
        Set<String> keys = new Set<String>();
        Refund_Rule__c rule = draft.Diagnosis__r.Rule__r;
        if (String.isNotBlank(rule?.Required_Facts__c)) {
            for (String key : rule.Required_Facts__c.split(';')) {
                keys.add(key.trim());
            }
        }
        if (String.isNotBlank(rule?.Conditions__c)) {
            // The engine refuses a rule it can't read, so a saved diagnosis always has readable conditions
            for (Object item : (List<Object>) JSON.deserializeUntyped(rule.Conditions__c)) {
                keys.add((String) ((Map<String, Object>) item).get('field'));
            }
        }
        return keys;
    }
}
