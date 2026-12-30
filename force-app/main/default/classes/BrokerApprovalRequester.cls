/** Agent action. Asks a broker to approve a draft. It can never approve and it files nothing. */
public with sharing class BrokerApprovalRequester {
    // The only routes that lead to a draft, and the kind of draft for each
    public static final Map<String, String> ACTION_TYPES = new Map<String, String>{
        'RESUBMIT' => 'Resubmission file',
        'CORRECT_THEN_RESUBMIT' => 'Correction request',
        'FIX_ACCOUNT' => 'Account fix'
    };

    public class Request {
        @InvocableVariable(label='case_id' description='Case Id or case number' required=true)
        public String case_id;
    }

    public class Result {
        @InvocableVariable(label='requested' description='True when an approval request was created')
        public Boolean requested = false;
        @InvocableVariable(label='draft_number' description='Number of the draft waiting for approval')
        public String draft_number;
        @InvocableVariable(label='message' description='What happens next, or which check failed')
        public String message;
    }

    @InvocableMethod(label='Request_Broker_Approval_For_Draft' description='Creates a draft action for a broker to approve. Files nothing')
    public static List<Result> request(List<Request> requests) {
        List<String> keys = new List<String>();
        for (Request r : requests) {
            keys.add(r.case_id);
        }
        Map<String, Case> cases = RefundCaseFinder.byKeys(keys);
        Set<Id> caseIds = new Set<Id>();
        for (Case c : cases.values()) {
            caseIds.add(c.Id);
        }
        Set<Id> withDraft = casesWithOpenDraft(caseIds);

        List<Result> results = new List<Result>();
        List<Result> pending = new List<Result>();
        List<Draft_Action__c> drafts = new List<Draft_Action__c>();
        for (Request r : requests) {
            Result res = new Result();
            results.add(res);
            Case c = cases.get(r.case_id);
            if (c == null) {
                res.message = RefundCaseFinder.noCase(r.case_id);
                continue;
            }
            String problem = failedCheck(c, withDraft);
            if (problem != null) {
                res.message = 'No approval request was made for case ' + c.CaseNumber + ': ' + problem;
                continue;
            }
            // A second request for this case in the same call must be refused too
            withDraft.add(c.Id);
            pending.add(res);
            drafts.add(new Draft_Action__c(
                Diagnosis__c = c.Current_Diagnosis__c,
                Approval_Status__c = 'Requested',
                Requested_By__c = UserInfo.getUserId(),
                Action_Type__c = ACTION_TYPES.get(c.Current_Diagnosis__r.Route__c)
            ));
        }
        // as system: users can't write Requested_By__c, so nobody can ask in another person's name
        insert as system drafts;

        Map<Id, Draft_Action__c> names = new Map<Id, Draft_Action__c>([SELECT Name FROM Draft_Action__c WHERE Id IN :drafts]);
        for (Integer i = 0; i < drafts.size(); i++) {
            Result res = pending[i];
            res.requested = true;
            res.draft_number = names.get(drafts[i].Id).Name;
            res.message = 'Approval requested: ' + res.draft_number + ' (' + drafts[i].Action_Type__c + ').\n'
                + 'A different person with broker rights must approve it in Salesforce.\n'
                + 'This assistant can\'t approve it.\nNothing has been filed.';
        }
        return results;
    }

    /** Null when every check passes. */
    private static String failedCheck(Case c, Set<Id> withDraft) {
        if (c.Current_Diagnosis__c == null) {
            return 'it has no current diagnosis. Diagnose it for today first.';
        }
        if (c.Current_Diagnosis__r.Needs_Human__c) {
            return 'the current diagnosis says a person must decide.';
        }
        // Facts or rules may have changed since the diagnosis was saved
        RefundRulesEngine.Result today = RefundRulesEngine.evaluate(c.Id, Date.today());
        if (today.needsHuman) {
            return 'run again today, the rules say a person must decide. Diagnose the case again.';
        }
        if (today.route != c.Current_Diagnosis__r.Route__c) {
            return 'the rules give a different route today from the current diagnosis. Diagnose the case again.';
        }
        if (!ACTION_TYPES.containsKey(today.route)) {
            return 'route ' + today.route + ' has nothing to draft.';
        }
        if (withDraft.contains(c.Id)) {
            return 'a draft for this case is already requested or approved.';
        }
        return null;
    }

    public static Set<Id> casesWithOpenDraft(Set<Id> caseIds) {
        Set<Id> result = new Set<Id>();
        for (Draft_Action__c draft : [
            SELECT Diagnosis__r.Case__c FROM Draft_Action__c
            WHERE Diagnosis__r.Case__c IN :caseIds AND Approval_Status__c IN ('Requested', 'Approved')
        ]) {
            result.add(draft.Diagnosis__r.Case__c);
        }
        return result;
    }
}