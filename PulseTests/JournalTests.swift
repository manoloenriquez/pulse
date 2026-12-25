import Foundation
import PulseCore
import Testing
@testable import Pulse

@Suite("Journal")
struct JournalTests {
    private let english = Locale(identifier: "en_US")
    private let german = Locale(identifier: "de_DE")

    @Test func numbersAcceptEitherDecimalSeparatorOfTheLocale() {
        #expect(JournalLogic.number(from: " 2.5 ", locale: english) == 2.5)
        #expect(JournalLogic.number(from: "2,5", locale: german) == 2.5)
        #expect(JournalLogic.number(from: "0", locale: english) == 0)
    }

    @Test(arguments: ["", "  ", "-1", "abc", "1.2.3", "1e3", "nan", "inf", "9999999"])
    func nonsenseIsNotAnAnswer(_ text: String) {
        #expect(JournalLogic.number(from: text, locale: english) == nil)
    }

    @Test func blankTextIsNotAnAnswer() {
        #expect(JournalLogic.text(from: " \n ") == nil)
        #expect(JournalLogic.text(from: " Slept badly ") == "Slept badly")
    }

    @Test func steppingStartsFromNothingAndNeverGoesNegative() {
        #expect(JournalLogic.stepped(nil, by: -1) == 0)
        #expect(JournalLogic.stepped(nil, by: 15) == 15)
        #expect(JournalLogic.stepped(1, by: -1) == 0)
        #expect(JournalLogic.step(forUnit: "min") == 15)
        #expect(JournalLogic.step(forUnit: "cups") == 1)
    }

    @Test func valuesMustMatchTheQuestionType() {
        #expect(JournalLogic.matches(.rating(3), .rating))
        #expect(!JournalLogic.matches(.yesNo(true), .number))
    }

    @Test func completenessSkipsDisabledAndTextQuestions() {
        let questions = [question("a"), question("b", type: .text), question("c", enabled: false), question("d", type: .rating)]
        let result = JournalLogic.completeness(questions: questions, answered: ["a", "b", "c"])
        #expect(result.done == 1)
        #expect(result.total == 2)
    }

    @Test func bulkNoCoversOnlyUnansweredEnabledYesNo() {
        let questions = [question("a"), question("b"), question("c", type: .number), question("d", enabled: false)]
        #expect(JournalLogic.unansweredYesNo(questions: questions, answered: ["a"]).map(\.id) == ["b"])
    }

    @Test func eveningIsDoneWhenNothingIsLeftToAsk() {
        let questions = [question("morning", moment: .morning), question("evening"), question("note", type: .text)]
        #expect(!JournalLogic.isEveningDone(questions: questions, answered: ["morning"]))
        #expect(JournalLogic.isEveningDone(questions: questions, answered: ["evening"]))
        #expect(JournalLogic.isEveningDone(questions: [question("morning", moment: .morning)], answered: []))
    }

    @Test func clockMinutesRoundTrip() {
        #expect(JournalLogic.clockMinutes(JournalLogic.clockDate(minutes: 1_345)) == 1_345)
    }

    private func question(_ id: String, type: JournalAnswerType = .yesNo, moment: JournalMoment = .evening,
                          enabled: Bool = true) -> JournalQuestion {
        JournalQuestion(id: id, prompt: id, shortName: id, answerType: type, moment: moment, symbolName: "circle",
                        isEnabled: enabled, sortOrder: 0)
    }
}
