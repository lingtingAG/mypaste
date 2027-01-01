import AppKit
import Carbon.HIToolbox
import XCTest
@testable import MyPasteCore
@testable import MyPasteUI

@MainActor
final class HotKeyRoutingTests: XCTestCase {
    /// 别人的热键事件必须交还：Carbon 同一目标上返回 noErr 会让后续处理器不再收到事件
    func testHotKeyCenterDeclinesForeignHotKeyIDs() {
        let center = HotKeyCenter()
        XCTAssertFalse(center.dispatch(id: 1), "未登记的 hotkey id 必须返回未处理")
    }

    /// 倒计时处理器只认领自己注册的 Esc 热键
    func testCountdownEscapeHotkeyOnlyClaimsItsOwnID() {
        let own = EventHotKeyID(signature: CountdownEscapeHotkey.signature, id: CountdownEscapeHotkey.hotKeyID)
        XCTAssertTrue(CountdownEscapeHotkey.owns(own))
        XCTAssertFalse(
            CountdownEscapeHotkey.owns(EventHotKeyID(signature: OSType(0x4D_50_53_54), id: own.id)),
            "主热键中心的事件不能被倒计时处理器认领"
        )
        XCTAssertFalse(
            CountdownEscapeHotkey.owns(EventHotKeyID(signature: own.signature, id: own.id + 1)),
            "不同 id 的 Esc 热键不属于倒计时处理器"
        )
    }
}
