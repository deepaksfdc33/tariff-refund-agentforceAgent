/**
 * Agent action. Finds a refund rejection case by case number, declaration number, entry number or importer name.
 * Also holds the case lookup and formatting that the other refund actions share.
 */
public with sharing class RefundCaseFinder {
    private static final Integer MAX_CASES = 2000;
    private static final Integer MAX_LISTED = 10;
    // Words people put around an identifier that are not part of it
    private static final Set<String> FILLER = new Set<String>{
        'case', 'cases', 'entry', 'number', 'no', 'declaration', 'importer', 'account', 'record', 'named', 'called',
        'find', 'show', 'me', 'please', 'for', 'the', 'about', 'look', 'up', 'lookup'
    };

    public class Request {
        @InvocableVariable(label='search_text' description='Case number, declaration number, entry number or importer name' required=true)
        public String search_text;
    }

    public class Result {
        @InvocableVariable(label='found' description='True only for exactly one confirmed match')
        public Boolean found = false;
        @InvocableVariable(label='case_id' description='Id of the matched case')
        public String case_id;
        @InvocableVariable(label='case_number' description='Number of the matched case')
        public String case_number;
        @InvocableVariable(label='can_request_approval' description='True when the saved diagnosis allows an approval request')
        public Boolean can_request_approval = false;
        @InvocableVariable(label='message' description='The case summary, the choices, or why nothing matched')
        public String message;
    }

    @InvocableMethod(label='Find_Case_By_Number_Entry_Or_Importer' description='Finds a refund rejection case by case number, declaration number, entry number or importer name')
    public static List<Result> find(List<Request> requests) {
        List<Case> cases = [
            SELECT CaseNumber, Declaration_Number__c, Error_Message__c, Amount_At_Risk__c, Current_Diagnosis__c,
                Current_Diagnosis__r.Name, Current_Diagnosis__r.Route__c, Current_Diagnosis__r.Needs_Human__c,
                Current_Diagnosis__r.As_Of_Date__c, Entry__r.Entry_Number__c, Entry__r.Entry_Type__c,
                Entry__r.Liquidation_Date__c, Entry__r.Importer__r.Name
            FROM Case
            WHERE RecordType.DeveloperName = 'Refund_Rejection'
            ORDER BY CaseNumber DESC
            LIMIT :MAX_CASES
        ];

        List<Result> results = new List<Result>();
        Map<Id, Case> matched = new Map<Id, Case>();
        List<Case> singles = new List<Case>();
        for (Request r : requests) {
            Result res = new Result();
            results.add(res);
            Case single = search(r.search_text, cases, res);
            singles.add(single);
            if (single != null) {
                matched.put(single.Id, single);
            }
        }

        Map<Id, Integer> noteCounts = new Map<Id, Integer>();
        for (AggregateResult row : [
            SELECT Case__c caseId, COUNT(Id) total FROM Broker_Note__c WHERE Case__c IN :matched.keySet() GROUP BY Case__c
        ]) {
            noteCounts.put((Id) row.get('caseId'), (Integer) row.get('total'));
        }
        Set<Id> withDraft = BrokerApprovalRequester.casesWithOpenDraft(matched.keySet());

        for (Integer i = 0; i < results.size(); i++) {
            Case c = singles[i];
            if (c == null) {
                continue;
            }
            Result res = results[i];
            res.found = true;
            res.case_id = c.Id;
            res.case_number = c.CaseNumber;
            res.can_request_approval = c.Current_Diagnosis__c != null && !c.Current_Diagnosis__r.Needs_Human__c
                && BrokerApprovalRequester.ACTION_TYPES.containsKey(c.Current_Diagnosis__r.Route__c)
                && !withDraft.contains(c.Id);
            res.message = summary(c, noteCounts.containsKey(c.Id) ? noteCounts.get(c.Id) : 0);
        }
        return results;
    }

    /** Returns the case only for exactly one confirmed match. Otherwise writes the reason into the result. */
    private static Case search(String text, List<Case> cases, Result res) {
        if (String.isBlank(text)) {
            res.message = 'Give a case number, declaration number, entry number or importer name.';
            return null;
        }
        if (cases.isEmpty()) {
            res.message = 'I couldn\'t check: there are no refund rejection cases I can read, so nothing was compared.';
            return null;
        }
        List<String> words = new List<String>();
        for (String word : text.trim().toLowerCase().split('[\\s#:,;?!"]+')) {
            if (word != '' && !FILLER.contains(word.removeEnd('.'))) {
                words.add(word);
            }
        }
        String phrase = String.join(words, ' ').removeEnd('.');

        // Each kind of identifier in turn: the first kind that matches anything wins
        List<Case> matches = byCaseNumber(words, cases);
        if (matches.isEmpty()) {
            matches = byIdentifier(text, cases, true);
        }
        if (matches.isEmpty()) {
            matches = byIdentifier(text, cases, false);
        }
        if (matches.isEmpty()) {
            matches = byName(text.trim().toLowerCase(), phrase, cases);
        }
        if (matches.size() == 1) {
            return matches[0];
        }
        if (matches.size() > 1) {
            res.message = matches.size() + ' cases match "' + text.trim() + '". Which one do you mean?\n' + listed(matches);
            return null;
        }

        // A close spelling is only a suggestion, never a match
        List<Case> close = closeSpellings(phrase, cases);
        if (!close.isEmpty()) {
            res.message = 'No exact match for "' + text.trim() + '". Did you mean one of these?\n' + listed(close);
            return null;
        }
        res.message = 'I searched case numbers, declaration numbers, entry numbers and importer names in '
            + cases.size() + (cases.size() == MAX_CASES ? ' of the newest' : '') + ' refund cases for "' + text.trim()
            + '". No case matched it.';
        return null;
    }

    private static List<Case> byCaseNumber(List<String> words, List<Case> cases) {
        Set<String> wanted = new Set<String>();
        for (String word : words) {
            String value = word.removeEnd('.');
            // Only when every remaining word is a number, so digits inside a name or entry number don't count
            if (!value.isNumeric()) {
                return new List<Case>();
            }
            wanted.add(withoutZeros(value));
        }
        List<Case> matches = new List<Case>();
        for (Case c : cases) {
            if (wanted.contains(withoutZeros(c.CaseNumber))) {
                matches.add(c);
            }
        }
        return matches;
    }

    /** Declaration or entry number, ignoring dashes, spaces and letter case. */
    private static List<Case> byIdentifier(String text, List<Case> cases, Boolean declaration) {
        String haystack = squash(text);
        List<Case> matches = new List<Case>();
        for (Case c : cases) {
            String identifier = squash(declaration ? c.Declaration_Number__c : c.Entry__r?.Entry_Number__c);
            if (identifier != '' && haystack.contains(identifier)) {
                matches.add(c);
            }
        }
        return matches;
    }

    private static List<Case> byName(String raw, String phrase, List<Case> cases) {
        List<Case> matches = new List<Case>();
        for (Case c : cases) {
            String name = c.Entry__r?.Importer__r?.Name?.toLowerCase();
            // Under three characters would match almost every name
            if (name != null && ((raw.length() > 2 && name.contains(raw)) || (phrase.length() > 2 && name.contains(phrase)))) {
                matches.add(c);
            }
        }
        return matches;
    }

    /** At most two letters off the whole name, or every longer word typed is that close to a word of the name. */
    private static List<Case> closeSpellings(String phrase, List<Case> cases) {
        List<String> typed = longWords(phrase);
        List<Case> matches = new List<Case>();
        for (Case c : cases) {
            String name = c.Entry__r?.Importer__r?.Name?.toLowerCase();
            if (name == null || phrase.length() < 4) {
                continue;
            }
            Boolean wordsClose = !typed.isEmpty();
            for (String word : typed) {
                Boolean near = false;
                for (String candidate : longWords(name)) {
                    near = near || word.getLevenshteinDistance(candidate) <= 2;
                }
                wordsClose = wordsClose && near;
            }
            if (wordsClose || phrase.getLevenshteinDistance(name) <= 2) {
                matches.add(c);
            }
        }
        return matches;
    }

    private static List<String> longWords(String text) {
        List<String> words = new List<String>();
        for (String word : text.split('[^a-z0-9]+')) {
            if (word.length() >= 4 && !word.isNumeric()) {
                words.add(word);
            }
        }
        return words;
    }

    private static String listed(List<Case> matches) {
        List<String> lines = new List<String>();
        for (Case c : matches) {
            if (lines.size() == MAX_LISTED) {
                lines.add('...and ' + (matches.size() - MAX_LISTED) + ' more. Give an entry number or case number.');
                break;
            }
            lines.add(c.CaseNumber + ' | ' + importerName(c) + ' | ' + c.Entry__r?.Entry_Number__c + ' | ' + c.Error_Message__c);
        }
        return String.join(lines, '\n');
    }

    private static String summary(Case c, Integer notes) {
        List<String> lines = new List<String>{
            'Case ' + c.CaseNumber,
            'Declaration: ' + orNotRecorded(c.Declaration_Number__c),
            'Importer: ' + importerName(c),
            'Entry: ' + orNotRecorded(c.Entry__r?.Entry_Number__c),
            'Entry type: ' + orNotRecorded(c.Entry__r?.Entry_Type__c),
            'Rejection message: ' + orNotRecorded(c.Error_Message__c),
            'Amount at risk: ' + money(c.Amount_At_Risk__c),
            'Liquidation date: ' + (c.Entry__r?.Liquidation_Date__c == null ? 'not recorded' : String.valueOf(c.Entry__r.Liquidation_Date__c)),
            'Broker notes: ' + notes,
            'Last diagnosis: ' + (c.Current_Diagnosis__c == null ? 'none saved'
                : c.Current_Diagnosis__r.Name + ', ' + (c.Current_Diagnosis__r.Route__c == null ? 'no route yet' : c.Current_Diagnosis__r.Route__c)
                    + ', as of ' + String.valueOf(c.Current_Diagnosis__r.As_Of_Date__c))
        };
        return String.join(lines, '\n');
    }

    /** Refund cases keyed by what the caller typed: a case Id or a case number. Unknown keys are absent. */
    public static Map<String, Case> byKeys(List<String> keys) {
        Set<Id> ids = new Set<Id>();
        Set<String> numbers = new Set<String>();
        for (String key : keys) {
            if (String.isBlank(key)) {
                continue;
            }
            Id caseId = asCaseId(key.trim());
            if (caseId != null) {
                ids.add(caseId);
            } else {
                numbers.add(key.trim());
                numbers.add(key.trim().leftPad(8, '0'));
            }
        }
        Map<String, Case> byIdOrNumber = new Map<String, Case>();
        for (Case c : [
            SELECT CaseNumber, Error_Message__c, Entry__c, Current_Diagnosis__c, Current_Diagnosis__r.Route__c,
                Current_Diagnosis__r.Needs_Human__c, Entry__r.Entry_Number__c, Entry__r.Entry_Type__c,
                Entry__r.Correction_Payment_Posted__c, Entry__r.Has_Open_Protest__c, Entry__r.Importer__r.ACH_Enrolled__c
            FROM Case
            WHERE (Id IN :ids OR CaseNumber IN :numbers) AND RecordType.DeveloperName = 'Refund_Rejection'
        ]) {
            byIdOrNumber.put(c.Id, c);
            byIdOrNumber.put(c.CaseNumber, c);
        }
        Map<String, Case> result = new Map<String, Case>();
        for (String key : keys) {
            if (String.isBlank(key)) {
                continue;
            }
            Id caseId = asCaseId(key.trim());
            Case c = caseId != null ? byIdOrNumber.get(caseId)
                : byIdOrNumber.containsKey(key.trim()) ? byIdOrNumber.get(key.trim())
                : byIdOrNumber.get(key.trim().leftPad(8, '0'));
            if (c != null) {
                result.put(key, c);
            }
        }
        return result;
    }

    public static String noCase(String key) {
        return String.isBlank(key) ? 'I couldn\'t check: give a case number or case Id.'
            : 'I couldn\'t check: no refund rejection case matched "' + key.trim() + '".';
    }

    private static Id asCaseId(String value) {
        if (value.length() != 15 && value.length() != 18) {
            return null;
        }
        try {
            Id result = Id.valueOf(value);
            return result.getSobjectType() == Case.SObjectType ? result : null;
        } catch (Exception e) {
            // Not an Id at all
            return null;
        }
    }

    public static String importerName(Case c) {
        return orNotRecorded(c.Entry__r?.Importer__r?.Name);
    }

    /** $12,345.67 */
    public static String money(Decimal amount) {
        if (amount == null) {
            return 'not recorded';
        }
        List<String> parts = amount.abs().setScale(2, System.RoundingMode.HALF_UP).toPlainString().split('\\.');
        String whole = parts[0];
        for (Integer i = whole.length() - 3; i > 0; i -= 3) {
            whole = whole.substring(0, i) + ',' + whole.substring(i);
        }
        return (amount < 0 ? '-$' : '$') + whole + '.' + parts[1];
    }

    private static String orNotRecorded(String value) {
        return String.isBlank(value) ? 'not recorded' : value;
    }

    private static String withoutZeros(String value) {
        return value.replaceFirst('^0+', '');
    }

    private static String squash(String value) {
        return value == null ? '' : value.toUpperCase().replaceAll('[^A-Z0-9]', '');
    }
}