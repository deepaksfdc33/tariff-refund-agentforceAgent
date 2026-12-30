/**
 * Agent action for brokers. First call (confirmed = false) checks the drafts and lists exactly what would happen.
 * Second call (confirmed = true) records the decision. Every check runs both times, and all drafts change or none do.
 */
public with sharing class DraftDecider {
    private static final Integer MAX_DRAFTS = 10;

    public class Request {
        @InvocableVariable(label='draft_ids' description='Draft numbers such as DA-000006, or record Ids, separated by commas' required=true)
        public String draft_ids;
        @InvocableVariable(label='decision' description='approve or reject' required=true)
        public String decision;
        @InvocableVariable(label='reason' description='Why the drafts are rejected. Required for reject')
        public String reason;
        @InvocableVariable(label='confirmed' description='True only after the broker confirmed the exact list')
        public Boolean confirmed;
    }

    public class Result {
        @InvocableVariable(label='done' description='True only when the decision was recorded')
        public Boolean done = false;
        @InvocableVariable(label='review_step' description='1 when the list is ready for the broker to confirm, otherwise 0')
        public Integer review_step = 0;
        @InvocableVariable(label='draft_numbers' description='The exact drafts the broker is asked to confirm')
        public String draft_numbers = '';
        @InvocableVariable(label='decision' description='The decision the broker is asked to confirm')
        public String decision = '';
        @InvocableVariable(label='reason' description='The rejection reason the broker is asked to confirm')
        public String reason = '';
        @InvocableVariable(label='message' description='What will happen, what was recorded, or why nothing was changed')
        public String message;
    }

    @InvocableMethod(label='Approve_Or_Reject_Drafts' description='Checks named drafts, then records a broker decision once it is confirmed')
    public static List<Result> decide(List<Request> requests) {
        List<Result> results = new List<Result>();
        for (Request r : requests) {
            Result res = new Result();
            results.add(res);
            if (!DraftReview.isBroker()) {
                res.message = DraftReview.NOT_BROKER;
                continue;
            }
            String decision = r.decision == null ? '' : r.decision.trim().toLowerCase();
            if (decision != 'approve' && decision != 'reject') {
                res.message = 'Nothing was changed: the decision must be approve or reject.';
                continue;
            }
            List<DraftReview> reviews = new List<DraftReview>();
            String problem = findDrafts(r.draft_ids, reviews);
            if (problem == null) {
                problem = decision == 'approve' ? approveProblem(reviews) : rejectProblem(r.reason);
            }
            if (problem != null) {
                res.message = 'Nothing was changed: ' + problem;
            } else if (r.confirmed == true) {
                save(reviews, decision, r.reason, res);
            } else {
                askToConfirm(reviews, decision, r.reason, res);
            }
        }
        return results;
    }

    /** Fills the list with every named draft, or says why it can't. A word such as "all" is not a draft. */
    private static String findDrafts(String text, List<DraftReview> reviews) {
        Set<String> names = new Set<String>();
        Set<Id> ids = new Set<Id>();
        List<String> tokens = new List<String>();
        for (String token : (text == null ? '' : text.trim()).split('[\\s,;]+')) {
            if (token == '') {
                continue;
            }
            tokens.add(token);
            if ((token.length() == 15 || token.length() == 18) && token instanceof Id) {
                ids.add((Id) token);
            } else {
                names.add(token.toUpperCase());
            }
        }
        if (tokens.isEmpty()) {
            return 'name each draft, such as DA-000006.';
        }
        Map<Id, Draft_Action__c> found = new Map<Id, Draft_Action__c>([
            SELECT Name, Approval_Status__c FROM Draft_Action__c WHERE Id IN :ids OR Name IN :names ORDER BY Name
        ]);
        Set<String> foundNames = new Set<String>();
        for (Draft_Action__c draft : found.values()) {
            foundNames.add(draft.Name.toUpperCase());
        }
        for (String token : tokens) {
            Boolean isId = (token.length() == 15 || token.length() == 18) && token instanceof Id;
            if (isId ? !found.containsKey((Id) token) : !foundNames.contains(token.toUpperCase())) {
                return 'I couldn\'t match "' + token + '" to a draft. Name each draft, such as DA-000006.';
            }
        }
        if (found.size() > MAX_DRAFTS) {
            return 'at most ' + MAX_DRAFTS + ' drafts can be decided at once.';
        }
        for (Draft_Action__c draft : found.values()) {
            if (draft.Approval_Status__c != 'Requested') {
                return draft.Name + ' is already ' + draft.Approval_Status__c.toLowerCase() + '.';
            }
        }
        reviews.addAll(DraftReview.load(found.keySet()).values());
        return null;
    }

    private static String approveProblem(List<DraftReview> reviews) {
        List<String> problems = new List<String>();
        for (DraftReview review : reviews) {
            // Nobody approves their own request
            if (review.draft.Requested_By__c == UserInfo.getUserId()) {
                problems.add(review.draft.Name + ' is your own request, so another broker must approve it');
                continue;
            }
            // Several at once only for confirmed, conflict-free RESUBMIT drafts
            String problem = reviews.size() > 1 ? review.batchProblem() : null;
            if (problem != null) {
                problems.add(review.draft.Name + ' must be approved on its own, because ' + problem);
                continue;
            }
            problem = review.approvalProblem();
            if (problem != null) {
                problems.add(review.draft.Name + ' can\'t be approved, because ' + problem);
            }
        }
        return problems.isEmpty() ? null : String.join(problems, '; ') + '.';
    }

    private static String rejectProblem(String reason) {
        if (String.isBlank(reason)) {
            return 'give a reason for the rejection.';
        }
        return reason.trim().length() > 1000 ? 'the reason must be 1000 characters or fewer.' : null;
    }

    private static void askToConfirm(List<DraftReview> reviews, String decision, String reason, Result res) {
        List<String> names = new List<String>();
        List<String> lines = new List<String>{ 'Ready to ' + decision + ' ' + count(reviews) + ':' };
        for (DraftReview review : reviews) {
            names.add(review.draft.Name);
            lines.add('- ' + review.title());
        }
        res.review_step = 1;
        res.draft_numbers = String.join(names, ', ');
        res.decision = decision;
        res.reason = decision == 'reject' ? reason.trim() : '';
        if (decision == 'reject') {
            lines.add('Reason: ' + res.reason);
        }
        lines.add('Nothing has been changed yet. Ask the broker to confirm this exact list.');
        res.message = String.join(lines, '\n');
    }

    private static void save(List<DraftReview> reviews, String decision, String reason, Result res) {
        List<Draft_Action__c> updates = new List<Draft_Action__c>();
        List<String> names = new List<String>();
        for (DraftReview review : reviews) {
            names.add(review.draft.Name);
            Draft_Action__c change = new Draft_Action__c(
                Id = review.draft.Id, Approval_Status__c = decision == 'approve' ? 'Approved' : 'Rejected'
            );
            if (decision == 'reject') {
                change.Rejection_Reason__c = reason.trim();
            }
            updates.add(change);
        }
        try {
            // User mode, all or none. The trigger stamps the approver and the validation rules check them.
            update as user updates;
        } catch (DmlException e) {
            res.message = 'Nothing was changed: ' + e.getDmlMessage(0);
            return;
        }
        res.done = true;
        res.message = (decision == 'approve' ? 'Approved ' : 'Rejected ') + count(reviews) + ': ' + String.join(names, ', ') + '.'
            + (decision == 'approve' ? ' You are recorded as the approver.' : ' Reason: ' + reason.trim()) + '\nNothing has been filed.';
    }

    private static String count(List<DraftReview> reviews) {
        return reviews.size() + (reviews.size() == 1 ? ' draft' : ' drafts');
    }
}