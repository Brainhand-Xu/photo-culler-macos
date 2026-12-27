import Foundation
import Observation

@main
struct LanguageTests {
    static func main() {
        let prefs = LanguagePreferences.shared
        if CommandLine.arguments.contains("--reopen") {
            precondition(prefs.selection == .english)
            precondition(StudioView.cull.title == "Cull")
            print("English preference restored")
            return
        }
        precondition(AppLanguage.system.usesEnglish(preferred: ["en-GB"]))
        precondition(!AppLanguage.system.usesEnglish(preferred: ["zh-Hans-CN"]))
        precondition(!AppLanguage.chinese.usesEnglish(preferred: ["en"]))
        precondition(AppLanguage.english.usesEnglish(preferred: ["zh"]))
        prefs.selection = .chinese
        precondition(StudioView.cull.title == "筛查")
        precondition(StudioFormat.photoTitle.dateFormat == "M月d日 HH:mm")
        precondition(ServiceText.display("来源已切换，请重新确认") == "来源已切换，请重新确认")
        let changed = DispatchSemaphore(value: 0)
        withObservationTracking {
            _ = StudioView.overview.title
        } onChange: {
            changed.signal()
        }
        prefs.selection = .english
        precondition(changed.wait(timeout: .now() + 1) == .success)
        precondition(StudioView.allCases.map(\.title) == ["Cull", "Grid", "Queue", "Scan", "Progress", "Activity"])
        precondition(StudioFormat.photoTitle.dateFormat == "MMM d, HH:mm")
        precondition(ServiceText.display("目标文件夹已不存在：/tmp/旅行照片") == "Destination missing: /tmp/旅行照片")
        precondition(ServiceText.display("上下方向拖影明显，另一个方向还算清楚，可能是手抖或快门太慢").hasPrefix("Vertical motion blur"))
        precondition(ServiceText.display("来源已切换，请重新确认") == "Source changed. Confirm again.")
        precondition(ServiceText.display("IMG_1234.HEIC") == "IMG_1234.HEIC")
        precondition("\(1, noun: "entry") / \(2, noun: "entry")" == "1 entry / 2 entries")
        precondition(UserDefaults.standard.synchronize())
        print("Language switching and translations OK")
    }
}
