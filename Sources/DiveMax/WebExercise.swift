#if DEBUG
import CryptoKit
import WebKit

/// Only the offline fixture loads the pinned environment. The parent gets
/// the official instruction before submission, then the official raw reward
/// after the agent has stopped. No DOM selector enters the planning path.
@MainActor enum WebExercise {
    static let hashes = [
        "buy-ticket": "3fe824df986782f1c1bc7e304fd718095988dc14045f2c56d7ca920179e73688",
        "generate-number": "de5a8412cd9a7462b6a71b94a4177e5f34e9c1adcd2f382617f2a0b5ba97cee1",
        "count-sides": "210d5d1c29c4b9b41ee573cbf69627d5acd1fefe95c92556d0f63e26b9e8f68e",
        "form-sequence": "5e556dc72ccd66c1d916d1614f6e4f7915899f1fe0a1cc94bc142a0a58b3cd8d",
        "email-inbox-delete": "605468c27877d5c305831355e5325b913dfb6ae7bcfdc0ddd86cea2da8a47e5a",
        "click-tab-2-medium": "4c75fafdc4e07af99918cfe31eedeb7eedd681204b67e92a09b9dfc794f1634c",
        "click-checkboxes-large": "07ace8e31c32990f4fb3ebcd50da509c50cf21cb723eb6e32e8ca32efd491804",
        "scroll-text-2": "142c16963b02fdc8f47b4f18685a23a8b766fcd8a345f2ad97f1d76e62292740",
        "identify-shape": "5626b05afeb2d66b6f2e0c1aba8a470afb8a32771c07cae2f5e44dcdcb8b62ba",
        "tic-tac-toe": "006040bfa6f4da9a691597dd925ce8f99c702e3b528892ce04bcac60ad419d45",
        "social-media": "5b12e22bf913a062cb7c771262178a015d794844c7a1244884dc02f73c06c590",
        "click-collapsible-2-nodelay": "62a0a1cc55e4fb87348f2a32cc57e3311869dde5b9852c5fca9dfed0ea8f049c",
        "odd-or-even": "5cac2e702078c425040506e245b87f3c0dba83de0b5c0d76df41e09a729b9680",
        "click-checkboxes-transfer": "4d8ba27c79b9571d744c5bbfc40a0a1ff7a6d80af258d33bff2f029bce3ebbad",
        "click-tab-2": "29bd510006026a9b2f9c7c05b2c8f6015e19788b3266c633ac245f0921f07ddd",
        "click-color": "04a7e54ebf4bd703076cc1911368857ee6bffb1529c38b04df32a6f58b147d6c",
        "social-media-all": "484d8a7efa9a8d6f958d3ab56e81bf83a7da09a250fa938614c251745d28b30c",
        "choose-date-medium": "a8a18a6a7cb4b99f69aa48d59b4e575521597d9beb80812e5109c6bce800dfd7",
        "read-table": "eaee6180ef3c7e9dd0f0d8477aca54495eab103d00c0f195b8e4db4ef06f268d",
        "read-table-2": "f2491ed238e411355852f61e0945233b213d91c17f64e0c656b4f4e3efc224e7",
        "find-word": "6aa3ec4ddf32917ae3df29fbf111139cc18fdd33906ad7d52765a01aba5d7268",
        "simple-arithmetic": "b77649b3a5d3fca1fc03b9b33ee4021215d52d3f63baa2eec3ef9be718a4685c",
        "simple-algebra": "d203be6640d086bba5f13a76ca18656ac4f660dc76a1adfc28894c9b6baa03bf",
        "enter-text-2": "8450434fa6ca4025a2ca4240ad20ae8a19fc6993ac5f237b2661edae8f9d58c1",
        "multi-layouts": "01662321225d1627c3a426e033555d8fd33f8e8b1e2a2bc36cd599f8477af2e1",
        "click-checkboxes": "129699ca4b588297ff68783a9a2e07c8b3a6f19848a31878974d773cd6bfa49e",
        "click-checkboxes-soft": "2438e84553e984b6d2f1c96d611c2db836364f18974a44ce7fd5f6c9e550a7d7",
        "click-tab-2-hard": "68023ef6b7f200e4106d8613c25185829705b00061a8ca8541c87a9649883b6a",
        "click-collapsible-2": "af0fb3839b2080e39dfd51329d285f20f11e2f987db0c84b60f1a5a3c6b21251",
        "search-engine": "9cec1f9d3c94d99ee68ec4b0386ab8d3387fa2dcf722b7d6f16af277c75088e8",
        "navigate-tree": "7d6f3c287b4c031f34a36cb9c623a8e90664f4b30773af9d431699a361c7bd27",
        "count-shape": "53dd95df77f959cdb2bbc7d9abcd13117963249ff7b8a89b17cb951c94d1190c",
        "multi-orderings": "8ed0d4ea65b73fcbf7c7b28938d407cce5b7c72af7bd512093879a7ec735e0dd",
        "click-button-sequence": "3fa2f63f7000a905c7bc8b6b5b6c1f83def679b7ff4bda39b09d4ae94ad4da7c",
        "use-spinner": "1bc5af807e89127497bf5d133cf06756905bae058db31eb5b925f28caa78ab98",
        "book-flight": "9022295ad2cfc2d7ea2a81ed9985de7b180a51d1afbc0cfadea6d1e2f92284ed",
        "choose-date": "4c8a3e316ca9cbce25b75d0e5dd480faf648af57f9197948575848a191f8f594",
        "daily-calendar": "6dec2248197e4e721b8768de9bcb2903f57948ea88127a0883e3169c755eb4f8",
        "order-food": "1fc678ad2b6373300c80694249901192c9d28fc7ade23fd61ca410fcc702632b",
        "phone-book": "ba63b1255962ae07bf27a00f923edf688754fb3efdd10108a58a46db7c211609",
        "form-sequence-2": "4ab6f5f128b1aadf7b111c3562ab968b4c449584576e3efab86c552362c5b973",
        "text-transform": "9158fb486953a4369b38bcf7c4fadceedffb3061561c3b94302893b096acf64d",
        "use-autocomplete": "224caddaede8d69be58eec5d71cbb2c531cebb3286c3fa1652c4ff49403bb60e",
        "click-menu-2": "5b7d070fea12b221cf9f544f7888c5536fd5c5a99378854e7749f71f7406dab1",
        "guess-number": "de59a0a400170e5f138190dc36ab2b3e4c2e4ec8b36ab3442b882d96b565d1ca",
        "ascending-numbers": "f757dfd0f0c2e070c237ee2400bea76600920e0769b4eab0727088508e45f98d",
        "find-greatest": "63583d046a1a5302e502775ac14118e0dfe53d4fa6c581f53fc26a974ab2b4c5",
        "visual-addition": "8a4c33f3173e51891f0a9b4a17cd7d8fc4eca2aacc18ddb6f082a65651f5657a",
        "grid-coordinate": "1b718f1771ec295d07c954441b4f03ca42507677b2ec8b91a208d9c3f5ff7178",
        "email-inbox-important": "ece7bb146257414aa1b76142f0ff7828ccb7bab381558e50f4afa37402b781f3",
        "click-dialog-2": "a46c4d7c4238a89be23487a4ab5a777039937984b4501571c3ba7cc6fadda98b",
        "number-checkboxes": "cae2db18e33f77076f15e667b980093b2960e4dd061636f481b9e8adf00d5a56",
        "click-shades": "ea5fab862734dff3d22af2ba63b53e3f170be9d7454af29f84572747ecc03813",
        "social-media-some": "d139b13d952fe48df4dce6f7fe866973fb18cd4cd0e486ad838d8da2d8ad6809",
        "text-editor": "786f968c87cb2ef512d58a5d9f2dd09d1d1a04ddb5502b56ce8ce055b2cc98c2",
        "choose-list": "33afcace3c1a19e33982eaf7cb658356d5a4236d1a70b0e133530dd9d1d5549b",
        "click-shape": "dd8ad8b2d221796f98ce42fb8c8a37a899da66e71701f0140f7534a460549494",
        "click-scroll-list": "47adc3b6023626d91d353e6e973da71a6a6dbf05d904ff9ae4152416d9758ebf",
        "enter-time": "e07c0c4761d1627b01e6a50907e5bcd6b7c56442d5dc8aafb787e1e044a7b716",
        "click-option": "49f1a994dd8b4c46ccb34438d096fea8c8f21e4cd775d692c544e9e42596c769",
        "click-pie": "0a22f9cb13abccf2b011eb73a6aa30c61e998e09c90b59b5ff4944b24a5a0a76",
    ]

    static func source(_ name: String) throws -> String {
        guard let expected = hashes[name] else { throw DiveError("未知练习环境") }
        let data = try Data(contentsOf: URL(fileURLWithPath: ".build/wob/" + name + ".html"))
        guard SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == expected,
            let html = String(data: data, encoding: .utf8)
        else { throw DiveError("请核对练习环境版本") }
        return html
    }

    static func play(_ view: WKWebView, window: NSPanel, seed: Int, title: String) async throws {
        // Allow time for networked reasoning. Hide only the changing timer,
        // leaving the original user-visible feedback alongside the exercise.
        let goal = try await view.callAsyncJavaScript(
            """
            Math.seedrandom(String(seed));
            core.EPISODE_MAX_TIME = 90000;
            document.getElementById("timer-countdown").parentElement.style.display = "none";
            core.startEpisodeReal();
            return document.getElementById('query').innerText;
            """, arguments: ["seed": seed], in: nil, contentWorld: .page)
        guard let text = goal as? String, (1...700).contains(text.count), !Policy.sensitive(text) else {
            throw DiveError("无法读取公开任务说明")
        }
        let message = try JSONEncoder().encode(text)
        try FileHandle.standardOutput.write(contentsOf: message)
        window.title = title
        while true {
            guard let request = await Task.detached(operation: { readLine() }).value, request.utf8.count < 200 else {
                exit(2)
            }
            if request == "score" { break }
            // Deliver an ordinary mouse event solely to our own web view.
            // No DOM targeting, knowledge of the question, or system input.
            guard !NSApp.isActive, window.ignoresMouseEvents, window.contentView === view,
                let p = try? JSONDecoder().decode([String: Double].self, from: Data(request.utf8)),
                let x = p["x"], let y = p["y"], x.isFinite, y.isFinite
            else { exit(2) }
            let base = window.convertPoint(fromScreen: NSPoint(x: window.frame.minX + x, y: window.frame.maxY - y))
            guard view.bounds.contains(view.convert(base, from: nil)) else { exit(2) }
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                guard
                    let event = NSEvent.mouseEvent(
                        with: type, location: base, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)
                else { exit(2) }
                window.sendEvent(event)
            }
        }
        let reward = try await view.callAsyncJavaScript(
            """
            return JSON.stringify({done:WOB_DONE_GLOBAL,raw:WOB_RAW_REWARD_GLOBAL,
                adjusted:WOB_REWARD_GLOBAL,episodes:WOB_EPISODE_ID});
            """, arguments: [:], in: nil, contentWorld: .page)
        guard let result = reward as? String else { throw DiveError("任务环境缺少回执") }
        try FileHandle.standardOutput.write(contentsOf: Data(result.utf8))
        window.orderOut(nil)
        exit(0)
    }
}
#endif
