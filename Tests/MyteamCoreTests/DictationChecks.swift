import Foundation
import MyteamChat

/// Voice input keeps every sentence: a pause must not replace what was said before.
@MainActor func checkDictationTranscript() {
    // macOS resets the transcription after a pause and marks the end with metadata.
    var reset = DictationTranscript()
    reset.update("今天", endsUtterance: false)
    reset.update("今天天气", endsUtterance: false)
    reset.update("今天天气很好。", endsUtterance: true)
    reset.update("我们", endsUtterance: false)
    reset.update("我们去公园。", endsUtterance: false)
    expect(reset.text == "今天天气很好。我们去公园。", "听写停顿后新句子接在前一句后面：\(reset.text)")
    reset.update("下午回来。", endsUtterance: true)
    reset.update("晚上", endsUtterance: false)
    expect(reset.text == "今天天气很好。我们去公园。下午回来。晚上", "三句以上也都保留：\(reset.text)")

    // No end-of-utterance signal: a much shorter, unrelated result still starts a new sentence.
    var silent = DictationTranscript()
    silent.update("第一句话已经说完了。", endsUtterance: false)
    silent.update("第二", endsUtterance: false)
    silent.update("第二句。", endsUtterance: false)
    expect(silent.text == "第一句话已经说完了。第二句。", "识别器重置但没有结束标记时也保留前一句：\(silent.text)")

    // Corrections within one sentence replace only that sentence.
    var fix = DictationTranscript()
    fix.update("写一份报告。", endsUtterance: true)
    fix.update("他明天", endsUtterance: false)
    fix.update("她明天来", endsUtterance: false)
    fix.update("她明天来开会。", endsUtterance: false)
    expect(fix.text == "写一份报告。她明天来开会。", "同一句里的修正只替换当前句：\(fix.text)")

    // A recognizer that keeps the finished sentence in later results is not doubled.
    var keeps = DictationTranscript()
    keeps.update("Hello there.", endsUtterance: true)
    keeps.update("Hello there. How", endsUtterance: false)
    keeps.update("Hello there. How are you?", endsUtterance: false)
    expect(keeps.text == "Hello there. How are you?", "结果里保留前一句时不重复：\(keeps.text)")

    // Text typed before dictation stays in front.
    expect(DictationTranscript.join("请整理：", reset.text).hasPrefix("请整理：今天天气很好。"), "听写前输入的文字保留在前面")
    expect(DictationTranscript.join("Draft", "more words") == "Draft more words", "英文之间加空格")
    expect(DictationTranscript.join("", "只有听写") == "只有听写", "空草稿直接填入听写")
    expect(DictationTranscript().isEmpty, "新的听写为空")
}

/// The recognizer's first word after a reset can be a single character.
@MainActor func checkDictationSingleCharacterReset() {
    var one = DictationTranscript()
    one.update("第一句话说完了。", endsUtterance: false)
    one.update("第", endsUtterance: false)
    one.update("第二句。", endsUtterance: false)
    expect(one.text == "第一句话说完了。第二句。", "新句只识别出一个字时也不覆盖前一句：\(one.text)")
    var trim = DictationTranscript()
    trim.update("我们去公园吧", endsUtterance: false)
    trim.update("我们去公园", endsUtterance: false)
    expect(trim.text == "我们去公园", "同一句删掉末尾的字仍是修正：\(trim.text)")
}
