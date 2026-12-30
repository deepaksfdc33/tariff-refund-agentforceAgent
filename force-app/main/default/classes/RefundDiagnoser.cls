/** Agent action. Runs the rules engine for a case and date, saves the diagnosis with its citations. */
public with sharing class RefundDiagnoser {
    private static final Map<String, String> MEANINGS = new Map<String, String>{
        'RESUBMIT' => 'file the entry again on a new CAPE declaration',
        'CORRECT_THEN_RESUBMIT' => 'file a post-summary correction first, then a new CAPE declaration',
        'WAIT' => 'nothing to file yet',
        'FIX_ACCOUNT' => 'add ACH bank details in the ACE Portal',
        'DROP' => 'no IEEPA duty to refund on this entry, a person confirms',
        'COUNSEL_REVIEW' => 'a licensed broker or lawyer must decide'
    };

    public class Request {
        @InvocableVariable(label='case_id' description='Case Id or case number' required=true)
        public String case_id;
        @InvocableVariable(label='as_of_date' description='Date to apply the rules for. Blank means today')
        public Date as_of_date;
    }

    public class Result {
        @InvocableVariable(label='route' description='Route decided by the rules, blank while facts are missing')
        public String route;
        @InvocableVariable(label='needs_human' description='A person must decide')
        public Boolean needs_human = true;
        @InvocableVariable(label='can_request_approval' description='True when an approval request is allowed')
        public Boolean can_request_approval = false;
        @InvocableVariable(label='diagnosis_number' description='Number of the saved diagnosis')
        public String diagnosis_number;
        @InvocableVariable(label='message' description='The answer with its deadline and cited notices')
        public String message;
    }

    @InvocableMethod(label='Diagnose_Rejection_As_Of_Date' description='Applies the refund rules to a case as of a date and saves the diagnosis')
    public static List<Result> diagnose(List<Request> requests) {
        List<String> keys = new List<String>();
        for (Request r : requests) {
            keys.add(r.case_id);
        }
        Map<String, Case> cases = RefundCaseFinder.byKeys(keys);

        List<Result> results = new List<Result>();
        List<Result> saved = new List<Result>();
        List<Diagnosis__c> diagnoses = new List<Diagnosis__c>();
        List<List<Guidance_Notice__c>> citedByRow = new List<List<Guidance_Notice__c>>();
        Map<Id, Integer> currentByCase = new Map<Id, Integer>();
        Set<String> ruleKeys = new Set<String>();
        List<String> rowRuleKeys = new List<String>();

        // The engine takes one case at a time
        for (Request r : requests) {
            Result res = new Result();
            results.add(res);
            Case c = cases.get(r.case_id);
            if (c == null) {
                res.message = RefundCaseFinder.noCase(r.case_id);
                continue;
            }
            Date asOf = r.as_of_date == null ? Date.today() : r.as_of_date;
            Boolean isToday = asOf == Date.today();
            RefundRulesEngine.Result answer = RefundRulesEngine.evaluate(c.Id, asOf);
            List<Guidance_Notice__c> notices = NoticesInForce.onDate(answer.noticeNumbers, asOf);

            res.route = answer.route;
            res.needs_human = answer.needsHuman;
            res.can_request_approval = isToday && !answer.needsHuman
                && BrokerApprovalRequester.ACTION_TYPES.containsKey(answer.route);
            res.message = explain(c, asOf, answer, notices);

            if (isToday) {
                currentByCase.put(c.Id, diagnoses.size());
            }
            ruleKeys.add(answer.ruleKey);
            rowRuleKeys.add(answer.ruleKey);
            citedByRow.add(notices);
            saved.add(res);
            diagnoses.add(new Diagnosis__c(
                Case__c = c.Id,
                As_Of_Date__c = asOf,
                Route__c = answer.route,
                Needs_Human__c = answer.needsHuman,
                Deadline__c = answer.deadline,
                Missing_Facts__c = String.join(answer.missingFacts, ', ').abbreviate(1000),
                Explanation__c = answer.message.abbreviate(4000)
            ));
        }
        if (diagnoses.isEmpty()) {
            return results;
        }

        Map<String, Id> rules = new Map<String, Id>();
        for (Refund_Rule__c rule : [SELECT Rule_Key__c FROM Refund_Rule__c WHERE Rule_Key__c IN :ruleKeys]) {
            rules.put(rule.Rule_Key__c, rule.Id);
        }
        for (Integer i = 0; i < diagnoses.size(); i++) {
            diagnoses[i].Rule__c = rules.get(rowRuleKeys[i]);
        }
        // as system: no user may create or edit a diagnosis, so only this code can write one
        insert as system diagnoses;

        List<Diagnosis_Citation__c> citations = new List<Diagnosis_Citation__c>();
        for (Integer i = 0; i < diagnoses.size(); i++) {
            for (Guidance_Notice__c notice : citedByRow[i]) {
                citations.add(new Diagnosis_Citation__c(
                    Diagnosis__c = diagnoses[i].Id,
                    Notice_Number__c = notice.Notice_Number__c,
                    Passage__c = notice.Summary__c,
                    Source_URL__c = notice.Source_URL__c,
                    In_Force__c = true
                ));
            }
        }
        // as system: citations are as protected as the diagnosis they support
        insert as system citations;

        // Only today's answer moves the case, because another date must never drive an approval
        List<Case> updates = new List<Case>();
        for (Id caseId : currentByCase.keySet()) {
            Diagnosis__c current = diagnoses[currentByCase.get(caseId)];
            updates.add(new Case(Id = caseId, Current_Diagnosis__c = current.Id, Action_Deadline__c = current.Deadline__c));
        }
        // as system: users can't edit Current_Diagnosis__c or Action_Deadline__c
        update as system updates;

        Map<Id, Diagnosis__c> names = new Map<Id, Diagnosis__c>([SELECT Name FROM Diagnosis__c WHERE Id IN :diagnoses]);
        for (Integer i = 0; i < diagnoses.size(); i++) {
            saved[i].diagnosis_number = names.get(diagnoses[i].Id).Name;
            saved[i].message += '\nSaved as ' + saved[i].diagnosis_number + '.';
        }
        return results;
    }

    private static String explain(Case c, Date asOf, RefundRulesEngine.Result answer, List<Guidance_Notice__c> notices) {
        List<String> lines = new List<String>{ 'Case ' + c.CaseNumber + ', as of ' + String.valueOf(asOf) + '.' };
        if (asOf != Date.today()) {
            lines.add('This is the answer for ' + String.valueOf(asOf) + ', not for today.');
        }
        lines.add(answer.route == null ? 'Route: none yet.' : 'Route: ' + answer.route + ' - ' + MEANINGS.get(answer.route) + '.');
        if (answer.needsHuman) {
            lines.add('A person must decide.');
        }
        lines.add(answer.message);
        if (!answer.missingFacts.isEmpty()) {
            lines.add('Missing facts: ' + String.join(answer.missingFacts, ', ') + '.');
        }
        if (answer.deadline == null) {
            lines.add('Deadline: none set.');
        } else {
            Integer days = asOf.daysBetween(answer.deadline);
            lines.add('Deadline: ' + String.valueOf(answer.deadline)
                + (days < 0 ? ', passed ' + -days + ' days before ' : ', ' + days + ' days left from ') + String.valueOf(asOf) + '.');
        }
        for (Guidance_Notice__c notice : notices) {
            lines.add(notice.Notice_Number__c + ' | ' + notice.Authority__c + ' | effective ' + String.valueOf(notice.Effective_From__c)
                + ' | ' + notice.Summary__c + ' | ' + notice.Source_URL__c);
        }
        if (answer.ruleKey == null) {
            lines.add('No rule decided this, so no notice is cited.');
        } else if (answer.noticeNumbers.isEmpty()) {
            lines.add('No CBP notice is on file for this rule, so none is cited.');
        } else if (notices.isEmpty()) {
            lines.add('No notice named by this rule could be checked as in force on ' + String.valueOf(asOf) + ', so none is cited.');
        }
        return String.join(lines, '\n');
    }
}