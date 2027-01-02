import Foundation
import LocalAuthentication

/// M0 容器探针：提前实测 LiveContainer 内两大不确定项。
/// 结果全部以文字返回界面显示，方便截图验收。
enum Probes {

    // MARK: - Face ID 探针

    /// 请求一次纯生物识别验证（不含密码回退，测的就是面容能不能弹）。
    /// 回调在主线程，result 为可直接显示的中文结果（含错误码）。
    static func runFaceIDProbe(completion: @escaping (String) -> Void) {
        let context = LAContext()
        context.localizedFallbackTitle = "" // 隐藏密码回退按钮，纯测面容
        var authError: NSError?
        let canEvaluate = context.canEvaluatePolicy(
            .deviceOwnerAuthenticationWithBiometrics, error: &authError)
        let biometryName: String
        switch context.biometryType {
        case .faceID: biometryName = "Face ID"
        case .touchID: biometryName = "Touch ID"
        case .opticID: biometryName = "Optic ID"
        case .none: biometryName = "无生物识别"
        @unknown default: biometryName = "未知(\(context.biometryType.rawValue))"
        }
        guard canEvaluate else {
            let code = authError?.code ?? -1
            let desc = authError?.localizedDescription ?? "无错误信息"
            completion("❌ 无法使用生物识别\n设备类型：\(biometryName)\n错误码：\(code)\n说明：\(desc)")
            return
        }
        context.evaluatePolicy(
            .deviceOwnerAuthenticationWithBiometrics,
            localizedReason: "验证身份以打开私密笔记"
        ) { success, error in
            DispatchQueue.main.async {
                if success {
                    completion("✅ 面容验证成功\n设备类型：\(biometryName)\n容器内 Face ID 可用")
                } else {
                    let nsError = error as NSError?
                    let code = nsError?.code ?? -1
                    let desc = nsError?.localizedDescription ?? "无错误信息"
                    completion("❌ 面容验证未通过\n设备类型：\(biometryName)\n错误码：\(code)\n说明：\(desc)")
                }
            }
        }
    }

    // MARK: - 文件探针

    static let probeFileName = "橘记文件探针.txt"

    /// 往 Documents 写测试文件，返回可直接显示的结果（含完整路径与目录清单）。
    static func runFileProbe() -> String {
        let fm = FileManager.default
        guard let documents = fm.urls(for: .documentDirectory, in: .userDomainMask).first else {
            return "❌ 找不到 Documents 目录"
        }
        let fileURL = documents.appendingPathComponent(probeFileName)
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let content = "橘记 M0 文件探针\n写入时间：\(formatter.string(from: Date()))\n如果你在文件 App 里看到这个文件，说明容器内文件可见。\n"
        do {
            try content.write(to: fileURL, atomically: true, encoding: .utf8)
        } catch {
            return "❌ 写入失败\n路径：\(fileURL.path)\n说明：\(error.localizedDescription)"
        }
        let listing = (try? fm.contentsOfDirectory(atPath: documents.path)) ?? []
        let listingText = listing.isEmpty ? "（空）" : listing.sorted().joined(separator: "\n")
        return "✅ 已写入测试文件\n路径：\(fileURL.path)\n\nDocuments 目录内容：\n\(listingText)\n\n请打开文件 App → 我的 iPhone，看有没有「橘记」文件夹和这个文件。"
    }
}
