# StitchWindow 的台前调度分组

在这台 Mac 上，WindowManager 接受发给缩略图窗口的定向 Shift 点按。合组由系统保存，指针可以留在原位，窗口也可以保持原尺寸。从侧栏添加应用时，自动合组会模拟 Shift 点按并激活新成员。从系统缩略图拖入时，合组由 macOS 完成。尚未验证到可直接写入成员列表、同时保持前台焦点的接口。

## 本机验证

环境为 macOS 27.4（26D5036l），单屏 1800 × 1169 点。测试用四个独立 AppKit 进程，A 为仿照 StitchWindow 的非激活底板，B、C 为普通应用，D 用来切走并检查分组。[Apple 台前调度指南](https://support.apple.com/zh-cn/guide/mac-help/mchl534ba392/27/mac/27)描述了系统分组的用户交互。

| 操作 | 可观察结果 |
| --- | --- |
| 依次将 B、C 加入 A 后切到 D | 左侧同一个按钮的 `AXWindowsIDs` 同时包含 A、B、C 的窗口编号 |
| A、B、C 均铺满可用桌面再合组 | 两个目标缩略图的横坐标为 −271 点。加入后各窗口恢复到自身的 1800 点宽度，指针采样位置未变 |
| 在 B、C 之间切换，保留上一窗口或切换后隐藏它 | 每种方式切换 8 次，每种采样 264 次。前台和目标窗口都到位，左侧按钮的成员和位置未变 |
| 激活 B 并执行“从组合中移除窗口”，再切到 D | 左侧分成 {A, C} 与 {B}，B 仍在运行 |

采样覆盖前台进程、窗口几何信息和辅助功能树。测试窗口独立于产品，采样无法证明实际应用的每一帧都没有闪动。多屏、多窗口、系统设置中关闭“显示最近使用的 App”和其他 macOS 版本尚待验证。

## 从侧栏添加应用

从「添加应用」选中运行中的应用后，先定位它的窗口。已有窗口直接合组。主窗口关闭、进程仍在运行时，首次扫描确认没有可用窗口便向系统请求重开一次。关窗后立即点击侧栏图标时，先重新查找同一应用的其他窗口，再决定是否重开。

开窗请求发出后，重复点击同一图标会立即重新扫描。等待期间底板继续跟随当前窗口，改选其他应用会结束等待。重新开窗时应用可能主动取得前台，台前调度会播放切换动画。

台前调度下，普通后台窗口和点过黄色最小化按钮的窗口都可能返回 `AXMinimized = false`。处理单个目标时，依据窗口状态和系统对合组操作的响应决定是否需要还原。

- 应用仍有主窗口时，直接 Shift 点按缩略图。窗口开始移动或目标应用已激活时，继续正常合组。
- 从已有组合最小化的 QQ 仍会报告主窗口。首次点按后的整个等待期间，如果底板一直在台前、目标未激活、同一进程的同一缩略图位置和尺寸始终未变，先在后台还原再合组。
- 窗口已失去主窗口标记，且系统明确返回应用没有主窗口和焦点窗口时，可以直接在后台还原。

后台还原仅用于独占缩略图、只有一个标准窗口的目标应用。隐藏期间通过标题栏按钮取得窗口，按原窗口编号核对后更新辅助功能引用。

用微信 4.2.1 验证时，每次从侧栏尚未加入微信的状态开始。成功切换后，检查微信获得焦点、上一应用隐藏、底板左侧留出 88 点且其余三边各留 8 点。切到组外应用后，核对微信与底板的编号出现在同一个缩略图中。

| 添加前的状态 | 验证结果 |
| --- | --- |
| 微信在当前组或另一个独立分组中打开 | 选中已有窗口并对齐 |
| 微信进程仍在运行，主窗口已关闭或应用已隐藏 | 一次选择即可打开主窗口并对齐 |
| 点按微信窗口的最小化按钮 | 还原原窗口并完成合组，切走再切回仍贴合 |
| 微信与未加入的其他应用共用一个缩略图 | 保留原组，提示手动拖入，当前窗口继续跟随 |

分别用独立 AppKit 应用、系统「时钟」和微信检查普通后台窗口与最小化窗口。点选前确认底板与上一窗口贴合，点选后连续采样底板的宽度、前台进程和目标窗口的位置。合组过程中底板保持原宽，目标窗口进入台前一次。切到组外应用后，底板与目标窗口出现在同一枚缩略图中。

用 QQ、飞书和微信分别点按红色关闭按钮，确认进程仍在运行且窗口列表已空。验证首次从「添加应用」选择、点击已有图标、关窗后立即点回三种操作。每次核对进程编号、前台焦点、底板边距和切走后的缩略图分组。另用延迟开窗的 AppKit 应用核对连续点击只收到一次重开请求。

## 多应用切换

切换前按系统窗口编号记录已经合组的成员。仍可通过辅助功能访问的窗口在隐藏时先应用共享位置和尺寸。确认它位于台前、底板已排在它后面，才隐藏组内其他已加入的应用。隐藏作用于整个进程，同一应用的其他窗口也会暂时消失。

有些应用在隐藏时会让原窗口引用失效。StitchWindow 在隐藏前记下窗口编号和标题栏的最小化按钮。切回时，通过按钮的 `AXWindow` 属性找回所属窗口。只有编号仍匹配，才在隐藏状态下应用最新的共享位置和尺寸。此过程仅读取按钮的属性。

需要重开窗口时，底板先恢复到普通窗口层。对由 StitchWindow 隐藏的应用，重开请求的 [`activates`](https://developer.apple.com/documentation/appkit/nsworkspace/openconfiguration/activates) 设为 `false`。窗口出现后，再按实际编号核对分组。若应用已销毁原窗口，则在新窗口可访问后对齐。

| 操作 | 独立 AppKit 窗口的检查结果 |
| --- | --- |
| 连续移动并缩放当前应用 16 次 | 另一应用保持隐藏，辅助功能接口读到的位置和尺寸保持不变 |
| 双击放大再还原、拖动底板、缩小后停止操作 | 当前应用和底板贴合，后台窗口保持原尺寸 |
| 切到组外再回来 | 系统缩略图显示底板和当前窗口，隐藏的应用仍可切回原组 |
| 在两个成员间连续切换 6 次 | 前台窗口使用最新的共享布局，上一应用隐藏 |
| 隐藏时销毁主窗口，收到重开请求后创建新窗口 | 按新窗口编号完成合组，底板位于新窗口正下方 |

系统缩略图的 `AXWindowsIDs` 仅列出当前可见的预览。验证合组时，应同时核对应用的隐藏状态、窗口编号，以及恢复显示后是否回到同一组。

## 从调度中心返回

拼接时底板使用 `.transient`，调度中心只显示当前应用的预览。独立显示欢迎页时，StitchWindow 恢复自己的预览。台前调度的分组关系仍按真实窗口编号核对。

退出调度中心后，前台进程可能保持不变，底板和应用却分属两个台前调度组。StitchWindow 从同一份系统窗口列表核对两者的实际位置和尺寸。只有一方在前台、另一方在缩略图中，且缩略图内的窗口编号都属于原组时，才恢复合组。

在本机，仅有一个可见窗口时，将底板加入台前可能创建新组，其他隐藏成员仍留在原组。恢复底板前，StitchWindow 从自己隐藏的原组成员中选取一个只有单个标准窗口的应用，核对窗口编号，并确认当前窗口能完全遮住它。仅在 Shift 点按期间让这个窗口参与分组，抬起后恢复隐藏。底板被系统激活时，立即排回当前窗口下方。

从调度中心直接切到组外应用时，系统可能分别显示底板和应用的缩略图。StitchWindow 等用户回到原组后再恢复组合，保持组外应用的焦点。

首次选中隐藏成员时，按原尺寸和窗口编号核实它与底板是否同台。已经同台的窗口直接激活。系统仍将其放在独立缩略图时，先按共享布局摆好窗口，再执行合组。合组中途改选时，按最后一次选择切换。

使用两个已加入的 AppKit 应用和一个组外应用验证。通过系统调度中心的辅助功能按钮选择窗口，检查前台进程、窗口层级、底板边距和后台应用的隐藏状态。切到组外应用后，检查底板与当前窗口的编号是否在同一枚台前调度缩略图中。

| 操作 | 验证结果 |
| --- | --- |
| 在调度中心选中当前应用 | 应用取得焦点，底板贴合在应用下方 |
| 在欢迎页打开调度中心 | StitchWindow 有独立的窗口预览 |
| 直接退出总览，或在合组过程中再次进入总览并停留 | 回到桌面后按原窗口编号恢复 |
| 选中组外应用，或在恢复中途切走 | 组外应用保留焦点，切回后继续恢复 |
| 退出调度中心后从侧栏反复切换应用 | 底板保持原位，已归组的窗口可直接切换，其他应用保持隐藏 |

另用两应用和六应用配置进行侧栏点击测试。共采样 78 次切换，覆盖快速连点、移动、缩放、从调度中心点选预览和切到组外再返回。每次从松开鼠标开始检查目标窗口的坐标和尺寸，首次显示均与底板内容区一致，切换完成后底板紧邻目标窗口下方。

## 拖入与拖出

开启台前调度后，将左侧缩略图或同组独立窗口拖进内容区，蒙版显示目标应用的图标和名称。独立窗口需要跟随指针平移，蒙版保持鼠标事件和焦点在原窗口。松手后，StitchWindow 核对拖入窗口的编号、前台进程和底板位置，再将该应用加入侧栏。

| 操作 | 预期结果 |
| --- | --- |
| 拖到空白欢迎页并松开 | 第一个应用对齐内容区左上角，已有的共享尺寸继续生效 |
| 拖进已有应用的内容区，移出后再拖回 | 蒙版随指针进入和离开，松手后只添加一次 |
| 直接拖到桌面、落在侧栏或离开内容区后松开 | 由台前调度处理，侧栏列表保持原样 |
| 快速拖入，再点击侧栏来回切换 | 焦点随选中项切换，当前窗口沿用共享位置和尺寸 |
| 将侧栏图标拖到桌面，再切走 | 独立窗口留在松手位置附近，切走后与底板共用系统缩略图 |
| 拖动独立窗口标题栏进入内容区 | 出现蒙版，松手后该窗口使用共享位置和尺寸 |
| 拖动独立窗口内的内容 | 窗口位置保持不变，侧栏保持原样 |
| 拖动侧栏图标到系统缩略图区域 | 有移出菜单的窗口单独成组，其他成员保持原组 |
| 从侧栏拖出后拖回原位 | 原图标复位，应用顺序和分组保持原样 |

## 读取与判定

- 从 `com.apple.WindowManager` 的辅助功能树依次读取 `sm.space`、`sm.strip`、按钮的 `AXWindowsIDs`。这是当前系统暴露的内部结构。按钮列表为空时，单凭这一点无法判断台前调度开关。
- 成员按 CGWindowID 匹配。进程有多个窗口时，PID 无法唯一定位成员。下方示例只接受单窗口缩略图，避免误操作已有组合。
- `AXAddToStage` 在本机多次返回成功，目标仍留在左侧。判断依据是原组与目标窗口共同在台前，切走后出现在同一个系统缩略图中。无需为了日常检测主动切到另一个应用。
- 拖出时需核对目标应用的当前主窗口。测试中，后台应用的移出菜单可能被禁用。目标处于前台且菜单项可用时，在 `AXMenuBar` 下找到 `AXIdentifier` 为 `_removeWindowFromStageManagerSet:` 的项，通过 [AXUIElementPerformAction](https://developer.apple.com/documentation/applicationservices/1462091-axuielementperformaction) 执行 `AXPress`。部分应用缺少该菜单项。应按最终分组判定移出结果。

## 定向合组示例

以下函数使用项目的 `AX` 工具和 [CGEvent.postToPid](https://developer.apple.com/documentation/coregraphics/cgevent/posttopid%28_%3A%29)。调用方需事先确认台前是所需分组，并传入该次操作预期的前台 PID。应用窗口编号用于查找成员，接收事件的窗口编号来自 WindowManager 在缩略图上的覆盖窗口。

一次发送可能没有产生分组变化。示例的返回值只记录事件是否已发出，不能直接用于更新 StitchWindow 的成员集合。45 毫秒是本机使用的按下与抬起间隔，系统没有对这一间隔作出保证。

```swift
import AppKit
import ApplicationServices

// 返回值只表示已向系统提交，分组结果需要从窗口状态另行确认。
@MainActor
func sendStageJoin(windowID: Int, owner: pid_t, expectedFront: pid_t) async -> Bool {
    guard AX.isTrusted, let manager = NSRunningApplication.runningApplications(
        withBundleIdentifier: "com.apple.WindowManager"
    ).first(where: { !$0.isTerminated }) else { return false }
    let pid = manager.processIdentifier
    let piles = AX.elements(AX.application(pid), kAXChildrenAttribute)
        .filter { AX.string($0, "AXIdentifier") == "sm.space" }
        .flatMap { AX.elements($0, kAXChildrenAttribute) }
        .filter { AX.string($0, "AXIdentifier") == "sm.strip" }
        .flatMap { AX.elements($0, kAXChildrenAttribute) }
    func matches(_ pile: AXUIElement) -> Bool {
        (AX.value(pile, "AXWindowsIDs") as? [Int]) == [windowID]
    }
    guard let pile = piles.first(where: matches), let frame = AX.frame(pile),
          let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], 0)
            as? [[String: Any]] else { return false }

    func bounds(_ row: [String: Any]) -> CGRect? {
        guard row[kCGWindowLayer as String] as? Int == 0,
              let data = row[kCGWindowBounds as String] as? NSDictionary else { return nil }
        return CGRect(dictionaryRepresentation: data)
    }
    guard let member = rows.first(where: { $0[kCGWindowNumber as String] as? Int == windowID }),
          member[kCGWindowOwnerPID as String] as? pid_t == owner,
          let rect = bounds(member) else { return false }
    let point = CGPoint(x: rect.midX, y: rect.midY)
    guard frame.contains(point),
          let overlay = rows.first(where: { bounds($0)?.contains(point) == true }),
          overlay[kCGWindowOwnerPID as String] as? pid_t == pid, bounds(overlay) == rect,
          let receiver = overlay[kCGWindowNumber as String] as? Int else { return false }

    let number = Int.random(in: 10...30000)
    func mouse(_ kind: NSEvent.EventType) -> CGEvent? {
        guard let event = NSEvent.mouseEvent(
            with: kind, location: .zero, modifierFlags: .shift,
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: receiver,
            context: nil, eventNumber: number, clickCount: 1,
            pressure: kind == .leftMouseDown ? 1 : 0
        )?.cgEvent else { return nil }
        event.location = point
        event.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(receiver))
        event.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(receiver))
        event.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(pid))
        return event
    }

    guard let down = mouse(.leftMouseDown), let up = mouse(.leftMouseUp),
          matches(pile), AX.frame(pile) == frame, !manager.isTerminated,
          NSWorkspace.shared.frontmostApplication?.processIdentifier == expectedFront,
          NSEvent.pressedMouseButtons == 0, !Task.isCancelled else { return false }
    down.postToPid(pid)
    // 任务取消时也要向同一接收窗口发送抬起事件。
    try? await Task.sleep(nanoseconds: 45_000_000)
    guard !manager.isTerminated else { return false }
    up.timestamp = UInt64(ProcessInfo.processInfo.systemUptime * 1_000_000_000)
    up.postToPid(pid)
    return true
}
```
