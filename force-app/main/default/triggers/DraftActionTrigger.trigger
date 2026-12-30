trigger DraftActionTrigger on Draft_Action__c (before insert, before update) {
    DraftActionApproval.beforeSave(Trigger.new, Trigger.oldMap);
}
