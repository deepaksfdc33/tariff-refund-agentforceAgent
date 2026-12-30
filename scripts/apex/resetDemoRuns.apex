// Clears what agent runs leave on the 20 demo cases (facts, diagnoses, drafts), so every test batch starts the same.
// It touches only cases CAPE-2026-0001 to 0020. It also removes requests you made by hand on those cases.
List<String> demo = new List<String>();
for (Integer i = 1; i <= 20; i++) {
    demo.add('CAPE-2026-' + String.valueOf(i).leftPad(4, '0'));
}
List<Case> cases = [SELECT Id FROM Case WHERE Declaration_Number__c IN :demo];
List<Case_Fact__c> facts = [SELECT Id FROM Case_Fact__c WHERE Case__c IN :cases];
List<Diagnosis__c> diagnoses = [SELECT Id FROM Diagnosis__c WHERE Case__c IN :cases];
System.debug('RESET facts ' + facts.size() + ', diagnoses with their citations and drafts ' + diagnoses.size());
delete facts;
delete diagnoses;
for (Case c : cases) {
    c.Action_Deadline__c = null;
}
update cases;
