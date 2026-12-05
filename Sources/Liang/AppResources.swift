import Foundation

/// Liang's own resource bundle (the VPS probe script). The packaged app keeps its
/// resource bundles in `Contents/Resources`; `swift run` keeps them beside the
/// binary, where `Bundle.module` looks. The logos and model colors live in LiangUI's.
enum AppResources {
    static let bundle: Bundle = {
        if let url = Bundle.main.resourceURL?.appendingPathComponent("Liang_Liang.bundle"),
           let bundle = Bundle(url: url) {
            return bundle
        }
        return Bundle.module
    }()
}
