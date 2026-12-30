/**
 * Decides what to do with a rejected refund entry on a given date.
 * All decisions come from Refund_Rule__c records. The agent only repeats what this class returns.
 *
 * Order of work: find the rules in force, collect the facts, pick a rule, apply its deadline.
 * Whenever the engine is unsure, the answer is COUNSEL_REVIEW or no route. It never guesses.
 */
public with sharing class RefundRulesEngine {
    private static final String COUNSEL_REVIEW = 'COUNSEL_REVIEW';
    private static final String NO_RULE_MESSAGE = 'I couldn\'t check this case: no rule covers this rejection on that date.';

    public class Result {
        @AuraEnabled public String route;
        @AuraEnabled public Date deadline;
        @AuraEnabled public List<String> missingFacts = new List<String>();
        @AuraEnabled public Boolean needsHuman = false;
        @AuraEnabled public String ruleKey;
        @AuraEnabled public List<String> noticeNumbers = new List<String>();
        @AuraEnabled public String message;
    }

    /** One fact about the case, with every source that states it. */
    private class Fact {
        Set<String> values = new Set<String>();
        List<String> sources = new List<String>();
        Boolean markedConflict = false;
        Boolean fromNote = false;

        // Two sources that disagree are a conflict, even if nobody marked them as one
        Boolean inConflict() {
            return markedConflict || values.size() > 1;
        }
    }

    /** How one rule compares with the facts. */
    private class Check {
        Refund_Rule__c rule;
        Boolean ruledOut = false;
        Boolean unreadable = false;
        Set<String> conflicts = new Set<String>();
        Set<String> missing = new Set<String>();
        Set<String> factsUsed = new Set<String>();
    }

    public static Result evaluate(Id caseId, Date asOfDate) {
        List<Case> found = [
            SELECT Error_Message__c, Entry__r.Entry_Type__c, Entry__r.Entry_Date__c, Entry__r.Liquidation_Date__c,
                Entry__r.Correction_Payment_Posted__c, Entry__r.Has_Open_Protest__c, Entry__r.Importer__r.ACH_Enrolled__c, Entry__c
            FROM Case
            WHERE Id = :caseId
        ];
        // Nothing to check: no such case, no date, or no entry to read facts from
        if (found.isEmpty() || asOfDate == null || found[0].Entry__c == null) {
            return needsPerson('I couldn\'t check this case: the case, its entry or the date is missing.');
        }
        Case rejected = found[0];

        List<Refund_Rule__c> rules = rulesInForce(rejected.Error_Message__c, asOfDate);
        Map<String, Fact> facts = collectFacts(rejected);

        // Rules arrive lowest priority number first. The first priority level that is not ruled out decides.
        List<Check> deciding = new List<Check>();
        for (Refund_Rule__c rule : rules) {
            if (!deciding.isEmpty() && deciding[0].rule.Priority__c != rule.Priority__c) {
                break;
            }
            Check check = checkRule(rule, facts);
            if (!check.ruledOut) {
                deciding.add(check);
            }
        }

        // No rule matches on that date: say it could not be checked, never "nothing found"
        if (deciding.isEmpty()) {
            return needsPerson(NO_RULE_MESSAGE);
        }

        Set<String> conflicts = new Set<String>();
        Set<String> missing = new Set<String>();
        for (Check check : deciding) {
            // A rule record that can't be read is not skipped, because skipping could let a weaker rule win
            if (check.unreadable) {
                return needsPerson('I couldn\'t check this case: the conditions on rule ' + check.rule.Rule_Key__c + ' can\'t be read.');
            }
            conflicts.addAll(check.conflicts);
            missing.addAll(check.missing);
        }

        // A fact the rule needs is in conflict: a person settles it, and both sources are named
        if (!conflicts.isEmpty()) {
            return needsPerson(conflictMessage(conflicts, facts));
        }

        // A required fact is missing: list it and give no route
        if (!missing.isEmpty()) {
            Result result = needsPerson('I can\'t give a route yet. Missing: ' + String.join(new List<String>(missing), ', ') + '.');
            result.route = null;
            result.missingFacts.addAll(missing);
            return result;
        }

        // Two rules tie on priority: the engine does not choose between them
        if (deciding.size() > 1) {
            List<String> keys = new List<String>();
            for (Check check : deciding) {
                keys.add(check.rule.Rule_Key__c);
            }
            return needsPerson('More than one rule applies with the same priority: ' + String.join(keys, ', ') + '. A person must decide.');
        }

        return applyRule(deciding[0], facts, rejected.Entry__r, asOfDate);
    }

    /** Rules for this message whose dates cover the case date. The start date counts; the end date does not. */
    private static List<Refund_Rule__c> rulesInForce(String errorMessage, Date asOfDate) {
        // Without this, a blank message would match rules that have no message
        if (String.isBlank(errorMessage)) {
            return new List<Refund_Rule__c>();
        }
        return [
            SELECT Rule_Key__c, Conditions__c, Required_Facts__c, Route__c, Priority__c, Deadline_Basis__c, Deadline_Days__c,
                Needs_Human__c, Notice_Number__c
            FROM Refund_Rule__c
            WHERE Error_Message__c = :errorMessage
                AND Effective_From__c <= :asOfDate
                AND (Effective_To__c = NULL OR Effective_To__c > :asOfDate)
            ORDER BY Priority__c ASC NULLS LAST, Rule_Key__c
        ];
    }

    /** Facts from the entry and importer records first, then facts recorded on the case. */
    private static Map<String, Fact> collectFacts(Case rejected) {
        Map<String, Fact> facts = new Map<String, Fact>();
        Entry__c entry = rejected.Entry__r;
        addFact(facts, 'entry_type', entry.Entry_Type__c, 'the entry record');
        addFact(facts, 'psc_payment_posted', String.valueOf(entry.Correction_Payment_Posted__c), 'the entry record');
        addFact(facts, 'has_open_protest', String.valueOf(entry.Has_Open_Protest__c), 'the entry record');
        addFact(facts, 'ach_enrolled', String.valueOf(entry.Importer__r.ACH_Enrolled__c), 'the importer record');

        for (Case_Fact__c recorded : [
            SELECT Name, Fact_Key__c, Fact_Value__c, State__c, Source_Note__r.Name
            FROM Case_Fact__c
            WHERE Case__c = :rejected.Id AND State__c IN ('Confirmed', 'Extracted', 'Conflict')
            ORDER BY Name
        ]) {
            String source = recorded.Source_Note__r?.Name == null ? 'case fact ' + recorded.Name : 'broker note ' + recorded.Source_Note__r.Name;
            Fact fact = addFact(facts, recorded.Fact_Key__c, recorded.Fact_Value__c, source);
            if (fact != null) {
                fact.markedConflict = fact.markedConflict || recorded.State__c == 'Conflict';
                fact.fromNote = fact.fromNote || recorded.State__c == 'Extracted';
            }
        }
        return facts;
    }

    /** A blank value is not a fact, so it stays missing. */
    private static Fact addFact(Map<String, Fact> facts, String key, String value, String source) {
        if (String.isBlank(key) || String.isBlank(value)) {
            return null;
        }
        if (!facts.containsKey(key)) {
            facts.put(key, new Fact());
        }
        Fact fact = facts.get(key);
        fact.values.add(value.trim().toLowerCase());
        fact.sources.add(source);
        return fact;
    }

    private static Check checkRule(Refund_Rule__c rule, Map<String, Fact> facts) {
        Check check = new Check();
        check.rule = rule;
        try {
            for (Object item : (List<Object>) JSON.deserializeUntyped(rule.Conditions__c)) {
                Map<String, Object> condition = (Map<String, Object>) item;
                String key = (String) condition.get('field');
                String expected = (String) condition.get('value');
                if (String.isBlank(key) || expected == null || condition.get('operator') != 'equals') {
                    check.unreadable = true;
                    return check;
                }
                check.factsUsed.add(key);
                Fact fact = facts.get(key);
                // A known fact that differs rules the rule out, whatever else is missing.
                // So a type 01 entry is never asked for a fact that only matters for type 06.
                if (fact != null && !fact.inConflict() && !fact.values.contains(expected.toLowerCase())) {
                    check.ruledOut = true;
                }
            }
        } catch (Exception e) {
            // Bad JSON in the rule record
            check.unreadable = true;
            return check;
        }

        if (String.isNotBlank(rule.Required_Facts__c)) {
            for (String key : rule.Required_Facts__c.split(';')) {
                check.factsUsed.add(key.trim());
            }
        }
        for (String key : check.factsUsed) {
            if (!facts.containsKey(key)) {
                check.missing.add(key);
            } else if (facts.get(key).inConflict()) {
                check.conflicts.add(key);
            }
        }
        return check;
    }

    /** Exactly one rule applies: return its route, unless its deadline has passed. */
    private static Result applyRule(Check check, Map<String, Fact> facts, Entry__c entry, Date asOfDate) {
        Refund_Rule__c rule = check.rule;
        Result result = new Result();
        result.ruleKey = rule.Rule_Key__c;
        // A rule without a route is not an answer
        result.route = String.isBlank(rule.Route__c) ? COUNSEL_REVIEW : rule.Route__c;
        result.needsHuman = rule.Needs_Human__c || result.route == COUNSEL_REVIEW;
        if (String.isNotBlank(rule.Notice_Number__c)) {
            for (String notice : rule.Notice_Number__c.split(';')) {
                result.noticeNumbers.add(notice.trim());
            }
        }
        result.message = 'Rule ' + rule.Rule_Key__c + ' applies on ' + String.valueOf(asOfDate) + '. Route: ' + result.route + '.';

        // No liquidation or entry date yet means no deadline yet, not a missing fact
        Date basis = rule.Deadline_Basis__c == 'Liquidation date' ? entry.Liquidation_Date__c
            : rule.Deadline_Basis__c == 'Entry date' ? entry.Entry_Date__c
            : null;
        if (basis != null && rule.Deadline_Days__c != null) {
            result.deadline = basis.addDays(rule.Deadline_Days__c.intValue());
            if (result.deadline < asOfDate) {
                // Deadline already passed: never RESUBMIT. The deadline day itself is still in time.
                result.route = COUNSEL_REVIEW;
                result.needsHuman = true;
                result.message = 'The deadline under rule ' + rule.Rule_Key__c + ' was ' + String.valueOf(result.deadline)
                    + ', before ' + String.valueOf(asOfDate) + '. Route: ' + COUNSEL_REVIEW + '.';
            } else {
                result.message += ' Deadline: ' + String.valueOf(result.deadline) + '.';
            }
        }

        // Say so when the answer rests on a broker note that nobody has confirmed
        for (String key : check.factsUsed) {
            if (facts.get(key).fromNote) {
                result.message += ' This relies on ' + key + ' = ' + String.join(new List<String>(facts.get(key).values), ', ')
                    + ', taken from ' + String.join(facts.get(key).sources, ' and ') + ' and not yet confirmed.';
            }
        }
        return result;
    }

    private static String conflictMessage(Set<String> conflicts, Map<String, Fact> facts) {
        List<String> parts = new List<String>();
        for (String key : conflicts) {
            parts.add(key + ' (' + String.join(facts.get(key).sources, ' and ') + ')');
        }
        return 'The sources disagree on ' + String.join(parts, '; ') + '. A person must settle this first.';
    }

    /** Every answer the engine is not sure of goes to a person. */
    private static Result needsPerson(String message) {
        Result result = new Result();
        result.route = COUNSEL_REVIEW;
        result.needsHuman = true;
        result.message = message;
        return result;
    }
}
