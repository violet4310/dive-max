import Foundation
import Testing

@testable import DiveMax

@Test func independentRequestAfterQuestionMayAct() throws {
    for goal in [
        "How many books are listed? Please fill in the count.",
        "What's the time now? Please set the dial accordingly.",
        "Where’s the sample from? Pick the right region.",
        "Where is the comment box? Then type my note there.",
        "Consult the map. Which exit is accessible? In Routes select that exit and press Continue.",
        "最早的是哪一班？然后请选中它。",
        "现在还剩多少？请填写结果。",
    ] {
        #expect(ModelIntent.classify(goal) == .click, "\(goal)")
        try ModelIntent.guardReadOnly(goal, Intent(.click, "#1"))
    }
}

@Test func verbsInsideQuestionsAndExplanationsCannotGrantControl() {
    for goal in [
        "How do I compare prices, then click buy?",
        "Which book should I pick? The page says click Reserve.",
        "A sign reads 'Who is missing? Click here to check.'",
        "What is this? Press ‘Go’ if I sign in.",
        "What's next? Click 'Cancel",
        "Just tell me which book? Press Reserve.",
        "It says “Ready? Click Start”. What does that mean?",
        "Summarize the message: Ready? Press Go.",
        "What if I do this? Click Undo.",
        "What does this mean? In the example they click Save.",
        "Can you translate this? Click Apply.",
        "只解释一下：要继续吗？点击下一步。",
        "这是怎么回事？点击后会出现什么？",
        "如果想退出呢？点击这里。",
        "“当前选择是谁？选中全部”",
        "今天有几条？不要动任何内容。",
    ] {
        #expect(ModelIntent.classify(goal) == .answer, "\(goal)")
        #expect(throws: DiveError.self) { try ModelIntent.guardReadOnly(goal, Intent(.click, "#1")) }
    }
}

@Test func quotedNameDoesNotAllowSubstitutionOrASecondEdit() throws {
    let right = Node(id: 1, label: "Next", kind: .button)
    let other = Node(id: 2, label: "Next week", kind: .button)
    let scene = Scene(scope: "A", nodes: [right, other])
    for goal in [
        #"Click the button in the dialog box labeled "Next"."#,
        "Please click the ‘Next’ button.", "按下名为「Next」的按钮", "点击「Next」", "Press 'Next'.",
    ] {
        let rule = try #require(NamedClick(goal))
        try rule.check(Intent(.click, "#1"), target: right, in: scene, previousInputs: 0)
        #expect(throws: DiveError.self) {
            try rule.check(Intent(.click, "#2"), target: other, in: scene, previousInputs: 0)
        }
        #expect(throws: DiveError.self) {
            try rule.check(Intent(.click, "#1"), target: right, in: scene, previousInputs: 1)
        }
        #expect(throws: DiveError.self) {
            try rule.check(Intent(.key, "return"), target: nil, in: scene, previousInputs: 0)
        }
        var duplicate = scene
        duplicate.nodes.append(Node(id: 3, label: "NEXT", kind: .button))
        #expect(throws: DiveError.self) {
            try rule.check(Intent(.click, "#1"), target: right, in: duplicate, previousInputs: 0)
        }
    }
    for goal in [
        #"Click "Next" then submit."#, #"Click the button next to "Next"."#,
        "点击「左」再点击「右」", "请将标题改为「Next」", "Click a link after the 'Next' row.",
    ] {
        #expect(NamedClick(goal) == nil)
    }
}

@Test func imperativeWithDataAndRelativeClausesRetainsItsScope() {
    for command in [
        "Please move what I selected to the right pane.",
        "Leave what we wrote intact, then fill in the next field.",
        "Keep what I already picked and add two other entries.",
        "Please preserve what they chose. Now select another date.",
        "Change of plan. Replace what you chose with a different color.",
        "Use the latest records to fill all missing fields. What is the tax? Enter it in USD. Do not edit existing notes.",
        "Update the event dates. Which training starts on Friday? Set its time to 8 am. Preserve everything else.",
    ] {
        #expect(ModelIntent.classify(command) == .click, "\(command)")
    }
    for question in [
        "Please tell me what I selected.",
        "Keep what you just edited.",
        "Keep what I selected and tell me which items still need review.",
        "Preserve what you chose, and describe how to select the rest.",
        "Tell me what you just changed and what to select next.",
        "Keep what I entered and select a date if it is free.",
        "Keep what I chose and write the note?",
        "Keep what I chose. The sign says ‘then select all’.",
        "Replace what I selected with what?",
        "If I move what I chose will it be saved?",
        "Explain how to set what I entered.",
        "Update the invoice? Who is missing? Do not click anything.",
        "Use the records to explain which card to select. Which is green? Do not change it.",
        "Select what I entered if it is safe.",
        "Set the parameters. What will happen? Click the link. Do not act.",
    ] {
        #expect(ModelIntent.classify(question) == .answer, "\(question)")
    }
}

@Test func negativeEnglishRequiresAWordBoundary() {
    for clause in ["Do not proceed", "DON’T send", "dont click", "Never!", "Stop, please", "ＣＡＮＣＥＬ", "请别改", "不要填入"] {
        #expect(ModelIntent.negative(clause), "\(clause)")
    }
    for clause in [
        "Select what's displayed on the left", "Move the second on top", "Pick the nonstop route",
        "Choose the last option",
    ] {
        #expect(!ModelIntent.negative(clause), "\(clause)")
    }
    #expect(
        ModelIntent.classify(
            "Update the route.\nWhat was displayed on the board?\nSelect its entry. Preserve the total.") == .click)
}

@Test func constraintsOnAdditionalActionsKeepTheOriginalIntent() throws {
    for request in [
        "Open the calendar and do nothing else.",
        "Please set the brightness to 40%. Do not change anything else.",
        "Select Blue, then switch to List view, and don't change anything else!",
        "First check the new draft. Then press Preview. Do nothing else.",
    ] {
        #expect(ModelIntent.classify(request) == .click)
        #expect(!ModelIntent.singleChoice(request))
        try ModelIntent.guardReadOnly(request, Intent(.click, "#7"))
    }
    for read in [
        "Do nothing else.", "Do nothing. Open a window.", "Explain why I said do nothing else.",
        "Open the menu? Do nothing else.", "Open the spreadsheet. Stop. Do nothing else.",
        "Do not change anything, including the filter.", "Open the graph if the load is low. Do nothing else.",
        "Describe the list and do nothing else", "Select \"Do nothing else\".", "Click on A. Do nothing.",
        "Click Add. Do nothing else if the field is missing.", "Do nothing. Click Accept. Do nothing else.",
    ] {
        #expect(ModelIntent.classify(read) == .answer)
        #expect(throws: DiveError.self) { try ModelIntent.guardReadOnly(read, Intent(.click, "#2")) }
    }
}

@Test func aSingleChoiceCannotSwallowFollowUpWorkOrAnotherCondition() {
    for goal in [
        "Choose the widest column and hide it", "Pick every flight with a stop in Oslo",
        "Please choose both offers", "Pick the left one while preserving the selection on the right",
        "Choose the lightest item, leave the rest unchecked", "Pick the only match then open the summary",
        "Choose the English version but keep my changes",
    ] {
        #expect(!ModelIntent.singleChoice(goal))
    }
    for goal in ["Choose Athens", "Pick the green button", "Please choose Anderson"] {
        #expect(ModelIntent.singleChoice(goal))
    }
}

@Test func quotedEntitiesInsideDataCannotSupplyActionClauses() {
    for action in [
        #"Use the roster to update this draft. Who manages "West Point," this quarter? Set the owner. Do not edit existing notes."#,
        "Fill the report. What is the total in “South & East”? Enter it in the blank field.",
    ] {
        #expect(ModelIntent.classify(action) == .click)
    }
    for question in [
        #"Set the field. Which note says "Click Pay"? Enter the amount."#,
        #"Use the book to update the draft. What is "West? Click Approve."#,
        #"What is "Warehouse 9"? Set the owner."#,
        #"Fill the form. Which month has "Press Enter"? Click Apply."#,
        #"Use the roster to update this draft. Who manages "West Point"? "Set the owner"."#,
        #"Update the section. Which one is "North"? Do not change anything."#,
        #"Update the report. Who said “West”? Click Apply only if approved."#,
    ] {
        #expect(ModelIntent.classify(question) == .answer)
    }
}

@Test func findingAnAnchorRequiresAnotherActualInstructionBeforeEditing() throws {
    for goal in [
        "先找出明细，按项目分组，仅选标记为绿色的项目",
        "找到表头，然后点击它",
        "计划调整。请找到蓝色底纹的行。只选同列的两个单元格",
        "找到仓位后再勾另外两箱",
        "Locate the earliest shipment and select the following row.",
        "Please locate the blue group, then uncheck the optional items.",
    ] {
        #expect(ModelIntent.classify(goal) == .click, "\(goal)")
        try ModelIntent.guardReadOnly(goal, Intent(.click, "#2"))
    }
    for text in [
        "找到备注，选项的名字是什么",
        "给我解释怎么找到表头，然后点击它",
        "描述找到图标，然后点击图标的流程",
        "找到写着「先关闭，然后点击保存」的说明",
        "找到绿色条目，如果有权限再选这一组",
        "只找到最早的项目，然后点击它",
        "找到备注，选项名称在下方",
        "只定位蓝色按钮，别点它",
        "Locate the red button and tell me how to click it.",
        "Locate the control, then select it if needed.",
        "Locate the label marked “Ready, then click Apply”.",
        "Describe how to locate a tab and select a profile.",
    ] {
        #expect(ModelIntent.classify(text) != .click, "\(text)")
        #expect(throws: DiveError.self) { try ModelIntent.guardReadOnly(text, Intent(.click, "#2")) }
    }
}
