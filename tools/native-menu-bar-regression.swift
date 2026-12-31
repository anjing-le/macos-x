import AppKit

@MainActor private final class TestVisibilityHandle: MenuVisibilityHandle {
    var invalidations = 0
    func invalidate() { invalidations += 1 }
}
@MainActor private final class TestVisibility: MenuVisibilityProviding {
    var available = true
    var automatic = true
    var lists: [[String]] = []
    var completions: [(MenuVisibilityHandle?) -> Void] = []
    var handles: [TestVisibilityHandle] = []
    func activate(allowing: [String], completion: @escaping (MenuVisibilityHandle?) -> Void) {
        lists.append(allowing)
        if automatic { let handle = TestVisibilityHandle(); handles.append(handle); completion(handle) }
        else { completions.append(completion) }
    }
    func finish(_ index: Int) -> TestVisibilityHandle {
        let handle = TestVisibilityHandle(); handles.append(handle); completions[index](handle); return handle
    }
}

// In-process input fixture only. These events are never posted to macOS.
extension MenuBarNativeShelf {
    fileprivate func fixtureEvent(_ type: CGEventType, at point: CGPoint, command: Bool = false) {
        let event: CGEvent
        if type == .flagsChanged {
            event = CGEvent(keyboardEventSource:nil,virtualKey:55,keyDown:command)!
            event.type = .flagsChanged; event.location = CGPoint(x:point.x,y:-point.y)
        } else {
            event = CGEvent(mouseEventSource:nil,mouseType:type,
                            mouseCursorPosition:CGPoint(x:point.x,y:-point.y),mouseButton:.left)!
        }
        event.flags = command ? .maskCommand : []
        observe(NSEvent(cgEvent: event)!)
    }
}

@main struct NativeMenuBarRegression {
    @MainActor static func main() async {
        // No AX messages or live window inventory: injected compositor snapshots
        // and a fake remote application verify the crash boundary itself.
        let point = CGPoint(x: 12, y: 12)
        let own = getpid(), remote = own + 100_000
        func window(_ pid: pid_t) -> [String: Any] {
            [kCGWindowOwnerPID as String: NSNumber(value: pid),
             kCGWindowBounds as String: ["X": 0, "Y": 0, "Width": 100, "Height": 30]]
        }
        var queries = 0
        let query: (AXUIElement, CGPoint) -> AXUIElement? = { app, position in
            var pid: pid_t = 0
            precondition(AXUIElementGetPid(app, &pid) == .success && pid == remote)
            precondition(position == point); queries += 1
            return app
        }
        let token = MenuBarReadToken()
        precondition(MenuBarRemoteHitTest.element(at: point, windows: [window(own), window(remote)], token: token, query: query) == nil)
        precondition(queries == 0, "Own-process windows must never enter background AppKit AX")
        precondition(MenuBarRemoteHitTest.element(at: point, windows: [], token: token, query: query) == nil)
        precondition(MenuBarRemoteHitTest.element(at: point, windows: [window(remote)], token: token, query: query) != nil)
        precondition(queries == 1, "Queries are scoped to the compositor's external owner")
        precondition(MenuBarRemoteHitTest.element(at: point, windows: [window(remote)], token: token, query: { _, _ in AXUIElementCreateApplication(own) }) == nil,
                     "Unexpected own-process results cannot be followed")
        token.cancel()
        precondition(MenuBarRemoteHitTest.element(at: point, windows: [window(remote)], token: token, query: query) == nil && queries == 1)
        do { try await run() }
        catch { FileHandle.standardError.write(Data("FAIL: \(error)\n".utf8)); exit(1) }
    }
    @MainActor static func run() async throws {
        var assertions = 0
        func check(_ condition: @autoclosure () -> Bool, _ message: String) throws {
            assertions += 1
            if !condition() { throw NSError(domain: "NativeMenuBarRegression", code: assertions, userInfo: [NSLocalizedDescriptionKey: message]) }
        }
        let suite = "cc.anjing.macos-x.native-bar-tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let a = "test.vpn", b = "test.chat"
        func setup(_ bridge: TestVisibility, saved: [String] = [a]) -> MenuBarNativeShelf {
            defaults.set(saved, forKey: "menuBarShelf.drawerBundles.v1")
            let shelf = MenuBarNativeShelf(defaults: defaults, visibility: bridge)
            shelf.permission = { true }; shelf.requestPermission = { false }
            shelf.runningApplications = { [.init(bundle: a, name: "VPN", pid: 101), .init(bundle: b, name: "Chat", pid: 102)] }
            shelf.pointer = { CGPoint(x: 100, y: 100) }; shelf.pressedButtons = { 0 }
            shelf.menuBands = { [CGRect(x: 0, y: 900, width: 1500, height: 80), CGRect(x: -1200, y: -100, width: 1200, height: 50)] }
            shelf.inputEnabled = false; shelf.environmentEnabled = false; shelf.collapseDelay = 0.01; shelf.startupRetryLimit = 0
            shelf.concealmentReadOverride = { [weak shelf] desired,_,_,done in
                let families = Dictionary(uniqueKeysWithValues: desired.map { ($0,MenuBarHiddenFamily(aliases:[$0],pids:[])) })
                done(.init(families:families,allowing:Set(shelf?.runningApplications().map(\.bundle) ?? [a,b]).subtracting(desired),rightAliases:[],protected:[]))
            }
            shelf.concealmentVerifyOverride = { _,_,done in done(true) }
            shelf.beginInteractionOverride = { _, receive in receive(101) }
            shelf.outsideInteractionOverride = { _, receive in receive(102) }
            shelf.readOverride = { _, done in done([.init(bundle: a, frame: .zero), .init(bundle: b, frame: .zero)]) }
            return shelf
        }
        func pause() async { try? await Task.sleep(nanoseconds: 35_000_000) }

        let apple = CGRect(x: 750, y: 0, width: 30, height: 24)
        let leftA = MenuBarEntry(bundle: a, frame: CGRect(x: 650, y: 0, width: 24, height: 24), pid: 101)
        let leftB = MenuBarEntry(bundle: b, frame: CGRect(x: 700, y: 0, width: 24, height: 24), pid: 102)
        let rightB = MenuBarEntry(bundle: b, frame: CGRect(x: 800, y: 0, width: 24, height: 24), pid: 102)
        func layout(_ entries: [MenuBarEntry], complete: Bool = true) -> MenuBarBoundaryLayout { .init(apple: apple, entries: entries, complete: complete) }
        // Runtime mocks live in the fixture's AppKit bar at y=940...964.
        // Convert into Quartz using the executing machine's real primary top;
        // CI and laptops do not have the same primary display dimensions.
        func nativeLayout(_ entries: [MenuBarEntry]) -> MenuBarBoundaryLayout {
            let offset = (NSScreen.screens.first?.frame.maxY ?? 0) - 964
            return .init(apple:apple.offsetBy(dx:0,dy:offset), entries:entries.map {
                .init(bundle:$0.bundle,frame:$0.frame.offsetBy(dx:0,dy:offset),pid:$0.pid,visible:$0.visible)
            },complete:true)
        }
        let ownPID: pid_t = 999
        let bar1 = CGRect(x:0,y:0,width:1500,height:24), bar2 = CGRect(x:1500,y:-240,width:2500,height:30)
        func container(_ pid: pid_t, _ x: CGFloat, second: Bool = false, id: CGWindowID? = nil) -> MenuBarContainer {
            .init(pid:pid,frame:CGRect(x:x,y:second ? -240 : 0,width:24,height:second ? 30 : 24),
                  surface:second ? bar2 : bar1,surfaceID:id ?? (second ? 2 : 1))
        }
        let identities: [pid_t:MenuBarOwnerIdentity] = [
            ownPID:.init(bundle:"fixture.own",aliases:["fixture.own"]),
            101:.init(bundle:a,aliases:[a]),102:.init(bundle:b,aliases:[b]),
            201:.init(bundle:"right.helper",aliases:["right.helper","right.parent"])]
        var expanded = MenuBarContainerSnapshot(entries:[container(ownPID,750),container(101,650),container(102,850)],complete:true)
        func concealment(_ snapshot:MenuBarContainerSnapshot, desired:Set<String> = [a,b], previous:MenuBarConcealmentPlan? = nil) -> MenuBarConcealmentPlan? {
            MenuBarConcealmentGuard.plan(snapshot:snapshot,own:ownPID,expectedApple:nil,identities:identities,
                runningBundles:["fixture.own",a,b],desired:desired,previous:previous)
        }
        let guarded = concealment(expanded)!
        try check(guarded.hidden == [a] && guarded.allowing.contains(b), "A fresh preflight corrects saved right-side membership without a drag event")
        let crossDisplay = MenuBarContainerSnapshot(entries:expanded.entries+[container(ownPID,3700,second:true),container(101,3800,second:true)],complete:true)
        try check(concealment(crossDisplay)?.hidden.isEmpty == true, "A right-side owner on any display overrides a left-side owner under a global restriction")
        let helperLayout = MenuBarContainerSnapshot(entries:expanded.entries+[container(201,900)],complete:true)
        let helperPlan = concealment(helperLayout,desired:[a,"right.parent"])!
        try check(helperPlan.hidden == [a] && helperPlan.allowing.isSuperset(of:["right.helper","right.parent"]), "Unlisted status helpers and enclosing app identities enter the right-side allowlist")
        let leftHelper = MenuBarContainerSnapshot(entries:[container(ownPID,750),container(201,650),container(102,850)],complete:true)
        let leftHelperPlan = concealment(leftHelper,desired:["right.parent"])!
        try check(leftHelperPlan.hidden == ["right.parent"] && !leftHelperPlan.allowing.contains("right.helper") && !leftHelperPlan.allowing.contains("right.parent"), "Hiding a selected helper family removes both helper and parent aliases instead of leaving a conflicting parent allowance")
        var sharedIdentities = identities
        sharedIdentities[202] = .init(bundle:"right.parent",aliases:["right.parent"])
        let shared = MenuBarContainerSnapshot(entries:leftHelper.entries+[container(202,900)],complete:true)
        let sharedPlan = MenuBarConcealmentGuard.plan(snapshot:shared,own:ownPID,expectedApple:nil,identities:sharedIdentities,
            runningBundles:["right.parent"],desired:["right.parent"],previous:nil)
        try check(sharedPlan?.hidden.isEmpty == true && sharedPlan?.allowing.contains("right.helper") == true, "A right-side main app protects its left-side helper even when their primary bundle identifiers differ")
        let unreadable = MenuBarContainerSnapshot(entries:expanded.entries+[container(333,900)],complete:true)
        try check(concealment(unreadable) == nil, "An unresolved visible owner cancels concealment rather than omitting it from the whitelist")
        let withoutApple = MenuBarContainerSnapshot(entries:expanded.entries+[container(101,3600,second:true)],complete:true)
        try check(concealment(withoutApple)?.hidden.isEmpty == true, "Another bar without a confirmed apple is protected rather than classified by a foreign boundary")
        try check(concealment(withoutApple)?.rightAliases.contains(a) == false, "Unconfirmed bar geometry cannot erase saved membership as if it were a confirmed right-side move")
        // Built-in display plus two external bars, one above and one below.
        // The upper bar lost the apple entirely: the two neighbours touch.
        let lower = CGRect(x:1986,y:982,width:1536,height:30)
        func bottom(_ pid:pid_t, _ x:CGFloat) -> MenuBarContainer {
            .init(pid:pid,frame:CGRect(x:x,y:982,width:24,height:30),surface:lower,surfaceID:3)
        }
        let base = expanded.entries + [bottom(101,3099),bottom(ownPID,3123),bottom(102,3147)]
        let absent = MenuBarContainerSnapshot(entries:base + [container(101,3727,second:true),container(102,3751,second:true)],complete:true)
        let restored = MenuBarContainerSnapshot(entries:absent.entries.dropLast() + [container(ownPID,3751,second:true),container(102,3775,second:true)],complete:true)
        let missingPlan = concealment(absent)!, restoredPlan = concealment(restored)!
        try check(missingPlan.apples.count == 2 && missingPlan.missingAppleBars == [bar2] && missingPlan.hidden.isEmpty,
                  "A lost external status item is distinct from an empty left side")
        try check(restoredPlan.apples.count == 3 && restoredPlan.hidden == [a] && restoredPlan.allowing.contains(b),
                  "Only the left family is collected after all three bars recover")
        try check(!MenuBarConcealmentGuard.preserves(restoredPlan,snapshot:absent),
                  "Losing just one copy of the apple fails postflight even if every right-side app remains")
        let none = MenuBarContainerSnapshot(entries:absent.entries.filter { $0.pid != ownPID },complete:true)
        try check(concealment(none)?.missingAppleBars.count == 3 && concealment(none)?.hidden.isEmpty == true,
                  "All copies missing is recoverable but never a valid restriction")
        try check(concealment(.init(entries:restored.entries+[bottom(ownPID,3199)],complete:true)) == nil,
                  "An ambiguous recording item cannot trigger repair")
        do {
            let bridge = TestVisibility(), shelf = setup(bridge,saved:[a,b])
            var reads = 0, repairs = 0
            shelf.repairApple = { repairs += 1; return true }
            shelf.concealmentReadOverride = { _,_,_,done in
                reads += 1; done(reads == 1 ? missingPlan : restoredPlan)
            }
            shelf.start()
            try check(repairs == 1 && bridge.lists.isEmpty && shelf.order == [a,b], "Registration neither writes membership nor applies an old plan")
            await pause()
            try check(reads == 2 && repairs == 1 && shelf.hidden && shelf.order == [a] && bridge.lists.first?.contains(b) == true,
                      "Only a fresh full preflight may resume normal concealment")
            shelf.stop()
        }
        do {
            let bridge = TestVisibility(), shelf = setup(bridge)
            var repairs = 0, reads = 0
            shelf.repairApple = { repairs += 1; return true }
            shelf.concealmentReadOverride = { _,_,_,done in reads += 1; done(missingPlan) }
            shelf.start(); await pause()
            shelf.applicationActivated(); await pause()
            try check(repairs == 1 && reads == 3 && shelf.issue != nil && !shelf.hasDismissal && bridge.lists.isEmpty,
                      "Persistent missing copies cannot restart registration through focus changes")
            shelf.environmentChanged(reset:true); await pause()
            try check(repairs == 1 && reads == 4, "A screen notification burst must not repeatedly register the button")
            shelf.retryConcealment(); shelf.stop(); await pause()
            try check(repairs == 2 && reads == 5 && !shelf.hasDismissal, "Explicit retry is bounded and stopping cancels the pending recheck")
        }
        do {
            let bridge = TestVisibility(), shelf = setup(bridge)
            var sample = restoredPlan, repairs = 0
            shelf.repairApple = { repairs += 1; return true }
            shelf.concealmentReadOverride = { _,_,_,done in done(sample) }
            shelf.start()
            sample = missingPlan; shelf.environmentChanged()
            try check(!shelf.hidden && bridge.handles.first?.invalidations == 1 && repairs == 0, "A restricted layout must expand before considering registration")
            sample = restoredPlan; await pause()
            try check(shelf.hidden && repairs == 0 && bridge.lists.count == 2, "Transient disappearance needs no re-registration when release restores the item")
            shelf.stop()
        }
        do {
            let bridge = TestVisibility(), shelf = setup(bridge)
            var sample = missingPlan
            shelf.repairApple = { sample = guarded; return true }
            shelf.concealmentReadOverride = { _,_,_,done in done(sample) }
            shelf.start(); await pause()
            try check(shelf.issue != nil && bridge.lists.isEmpty, "Dropping missing surfaces during reflow cannot certify recovery")
            sample = .init(families:[b:.init(aliases:[b],pids:[102])],allowing:[a],rightAliases:[a],
                           protected:[],apples:restoredPlan.apples)
            shelf.applicationActivated(); await pause()
            try check(shelf.issue != nil && bridge.lists.isEmpty, "Re-registration cannot collect a previously right-side owner")
            sample = restoredPlan
            shelf.applicationActivated(); await pause()
            try check(shelf.hidden && bridge.lists.count == 1, "Restoring the original side unblocks a fresh discovery")
            shelf.stop()
        }
        var resized = expanded
        resized = .init(entries:[container(ownPID,750),.init(pid:101,frame:CGRect(x:620,y:0,width:100,height:24),surface:bar1,surfaceID:1),container(102,850)],complete:true)
        func stable(_ second:MenuBarContainerSnapshot) -> MenuBarConcealmentPlan? {
            MenuBarConcealmentGuard.stablePlan(first:expanded,second:second,own:ownPID,expectedApple:nil,identities:identities,runningBundles:[a,b,"fixture.own"],desired:[a,b],previous:nil)
        }
        try check(stable(resized)?.hidden == [a],"Changing live-label width on the same side is not an unstable hiding decision")
        try check(stable(.init(entries:[container(ownPID,750),container(101,850),container(102,900)],complete:true)) == nil,"Crossing the apple between samples still rejects concealment")
        try check(stable(.init(entries:resized.entries,complete:false)) == nil,"Incomplete startup reads never become an accepted plan")
        let verified = MenuBarContainerSnapshot(entries:[container(ownPID,750,id:42),container(102,800,id:42)],complete:true)
        try check(MenuBarConcealmentGuard.preserves(guarded,snapshot:verified), "Actual visibility verification tolerates compositor window-ID rebuilds")
        try check(!MenuBarConcealmentGuard.preserves(guarded,snapshot:.init(entries:[container(ownPID,750)],complete:true)), "A disappeared right-side icon fails postflight even if activation reported success")
        try check(MenuBarConcealmentGuard.preserves(guarded,snapshot:expanded), "Retained logical AX nodes of concealed owners do not falsely undo concealment")
        try check(!MenuBarConcealmentGuard.preserves(guarded,snapshot:.init(entries:verified.entries,complete:false)), "Partial postflight data cannot confirm successful concealment")
        let hitGuarded = MenuBarConcealmentGuard.confirmingRenderedProtection(guarded,snapshot:expanded,hitOwner:{ $0.pid })
        try check(hitGuarded.renderedProtected.map(\.pid) == [102], "Only protected owners actually hit-testable before reflow require subsequent z-order verification")
        try check(MenuBarConcealmentGuard.preserves(hitGuarded,snapshot:expanded,hitOwner:{ $0.pid == 101 ? 102 : $0.pid }), "Logical hidden nodes may remain while protected original icons stay hit-testable")
        try check(!MenuBarConcealmentGuard.preserves(hitGuarded,snapshot:expanded,hitOwner:{ _ in 101 }), "A retained but now occluded right-side AX node cannot masquerade as a visible protected icon")
        try check(!MenuBarConcealmentGuard.preserves(hitGuarded,snapshot:expanded,hitOwner:{ _ in nil }), "Loss of a previously confirmed protected hit remains a verification failure")
        let overflowGuarded = MenuBarConcealmentGuard.confirmingRenderedProtection(guarded,snapshot:expanded,hitOwner:{ _ in 713 })
        try check(overflowGuarded.renderedProtected.isEmpty && overflowGuarded.protected.count == 1, "Pre-existing overflow is not newly lost visibility; its aliases and logical geometry remain protected")
        try check(MenuBarConcealmentGuard.preserves(overflowGuarded,snapshot:expanded,hitOwner:{ _ in nil }), "Unsupported or pre-existing invisible items do not disable all concealment through an invented baseline")
        try check(!MenuBarConcealmentGuard.preserves(overflowGuarded,snapshot:.init(entries:[container(ownPID,750)],complete:true),hitOwner:{ _ in nil }), "A missing protected logical owner still fails even without a confirmed baseline hit")
        try check(concealment(verified,previous:guarded)?.hidden == [a], "A verified hidden family survives harmless app changes without exposing the whole bar")
        do {
            let bridge=TestVisibility(), shelf=setup(bridge,saved:[a,b])
            shelf.concealmentReadOverride = { desired,previous,_,done in done(concealment(expanded,desired:desired,previous:previous)) }
            shelf.start()
            try check(shelf.order == [a] && shelf.hidden && bridge.lists.last?.contains(b) == true, "Startup repairs stale right-side membership before the first real restriction")
            shelf.hover(inside:true)
            expanded = .init(entries:[container(ownPID,750),container(101,850),container(102,650)],complete:true)
            shelf.observe(.moved); await pause()
            try check(shelf.hidden && shelf.order == [b] && bridge.lists.last?.contains(a) == true, "Fresh positions collect the new left owner and retain the moved-right owner even when drag observation was missed")
            shelf.stop()
            expanded = .init(entries:[container(ownPID,750),container(101,650),container(102,850)],complete:true)
        }
        do {
            let bridge=TestVisibility(), shelf=setup(bridge)
            shelf.concealmentVerifyOverride = { _,_,done in done(false) }
            shelf.start()
            try check(!shelf.hidden && shelf.wantsCollapsed && shelf.issue != nil && bridge.handles.first?.invalidations == 1, "A failed actual-visibility check immediately releases the restriction and suspends stale automatic retries without erasing user intent")
            shelf.observe(.moved); await pause()
            try check(bridge.lists.count == 1, "Postflight failure does not repeatedly flash icons on ordinary pointer movement")
            shelf.stop()
        }
        do {
            let bridge=TestVisibility(), shelf=setup(bridge)
            var pending:((MenuBarConcealmentPlan?)->Void)?
            shelf.concealmentReadOverride = { _,_,_,done in pending=done }
            shelf.start(); shelf.stop(); pending?(guarded)
            try check(bridge.lists.isEmpty && !shelf.busy, "A late preflight after stop cannot apply a restriction")
        }
        do {
            let bridge=TestVisibility(), shelf=setup(bridge)
            var pending:((Bool)->Void)?
            shelf.concealmentVerifyOverride = { _,_,done in pending=done }
            shelf.start(); shelf.hover(inside:true); pending?(true)
            try check(!shelf.hidden && !shelf.busy && bridge.handles.first?.invalidations == 1, "Hover cancels and invalidates the handle during pending postflight")
            shelf.stop()
        }
        do {
            let bridge = TestVisibility(), shelf = setup(bridge, saved: [])
            shelf.appleFrame = { CGRect(x:750,y:940,width:30,height:24) }
            shelf.pointer = { CGPoint(x:650,y:950) }
            var reads = 0
            shelf.boundaryReadOverride = { _, done in reads += 1; done(nativeLayout([leftA,rightB])) }
            shelf.start()
            shelf.fixtureEvent(.leftMouseDown, at: CGPoint(x:800,y:950))
            shelf.fixtureEvent(.leftMouseDragged, at: CGPoint(x:650,y:950))
            shelf.fixtureEvent(.leftMouseUp, at: CGPoint(x:650,y:950))
            await pause()
            try check(reads == 0 && shelf.order.isEmpty, "Ordinary drag through the event entry does not collect applications")
            shelf.fixtureEvent(.leftMouseDown, at: CGPoint(x:800,y:950), command:true)
            shelf.fixtureEvent(.leftMouseDragged, at: CGPoint(x:650,y:950), command:true)
            shelf.fixtureEvent(.leftMouseUp, at: CGPoint(x:650,y:950))
            await pause()
            try check(reads == 1 && shelf.order == [a] && shelf.hidden, "Actual event routing delivers Command down/drag/up to boundary grouping")
            shelf.showAll()
            shelf.fixtureEvent(.leftMouseDown, at: CGPoint(x:800,y:950), command:true)
            shelf.fixtureEvent(.leftMouseDragged, at: CGPoint(x:650,y:950), command:true)
            shelf.fixtureEvent(.leftMouseUp, at: CGPoint(x:650,y:950))
            shelf.showAll()
            await pause()
            try check(reads == 1 && !shelf.hidden && !shelf.wantsCollapsed, "Explicit show all also cancels already queued drag observations")
            shelf.stop()
        }
        do {
            let bridge = TestVisibility(), shelf = setup(bridge)
            shelf.appleFrame = { CGRect(x:750,y:940,width:30,height:24) }
            var pending: ((MenuBarBoundaryLayout?) -> Void)?
            shelf.boundaryReadOverride = { _, done in pending = done }
            shelf.start(); shelf.collectLeftOfApple(); shelf.showAll(); pending?(nativeLayout([leftA,rightB]))
            try check(!shelf.hidden && !shelf.wantsCollapsed && !shelf.reading, "Show all cancels pending grouping and stays expanded after stale completion")
            shelf.stop()
        }
        // The same process owns a native apple on each display. AppKit may
        // still expose only the primary one while the user drags on secondary.
        do {
            let bridge=TestVisibility(), shelf=setup(bridge)
            let normal=shelf.concealmentReadOverride!
            var ready=false, reads=0
            shelf.concealmentReadOverride = { desired,previous,token,done in
                reads += 1
                if ready { normal(desired,previous,token,done) } else { done(nil) }
            }
            shelf.start()
            try check(shelf.wantsCollapsed && !shelf.hidden && !shelf.busy,"A startup preflight failure preserves auto-collapse intent")
            shelf.observe(.moved); await pause(); shelf.observe(.moved); await pause()
            try check(reads == 1 && !shelf.hasDismissal,"A suspended attempt does not poll or flash on ordinary outside movement")
            ready=true; shelf.hover(inside:true); shelf.hover(inside:false); await pause()
            try check(reads == 2 && shelf.hidden,"A fresh bar visit resumes the five-second path with a new successful plan")
            shelf.stop()
        }
        do {
            let bridge=TestVisibility(), shelf=setup(bridge)
            let normal=shelf.concealmentReadOverride!
            var ready=false
            shelf.concealmentReadOverride = { d,p,t,done in if ready { normal(d,p,t,done) } else { done(nil) } }
            shelf.start(); ready=true; shelf.environmentChanged(); await pause()
            try check(shelf.hidden,"A real environment notification may recover a transient startup failure")
            shelf.stop()
        }
        do {
            let bridge=TestVisibility(), shelf=setup(bridge)
            let normal=shelf.concealmentReadOverride!
            shelf.concealmentReadOverride = { _,_,_,done in done(nil) }
            shelf.start(); shelf.showAll(); shelf.concealmentReadOverride=normal
            shelf.hover(inside:true); shelf.hover(inside:false); shelf.environmentChanged(); await pause()
            try check(!shelf.wantsCollapsed && !shelf.hidden && bridge.lists.isEmpty,"Explicit show-all remains distinct from a recoverable failure")
            shelf.stop()
        }
        do {
            let bridge=TestVisibility(), shelf=setup(bridge)
            shelf.startupRetryLimit=1
            let normal=shelf.concealmentReadOverride!
            var reads=0
            shelf.concealmentReadOverride = { d,p,t,done in reads += 1; if reads == 1 { done(nil) } else { normal(d,p,t,done) } }
            shelf.start(); await pause()
            try check(reads == 2 && shelf.hidden,"One bounded startup retry recovers after the apple/layout becomes ready without another user action")
            shelf.stop()
        }
        do {
            let bridge=TestVisibility(), shelf=setup(bridge)
            shelf.startupRetryLimit=1
            var reads=0
            shelf.concealmentReadOverride = { _,_,_,done in reads += 1;done(nil) }
            shelf.start();await pause();shelf.observe(.moved);await pause()
            try check(reads == 2 && !shelf.hasDismissal && bridge.lists.isEmpty,"Startup failure retries once then stops; it never becomes an idle scan or unsafe activation")
            shelf.stop()
        }
        do {
            let bridge=TestVisibility(), shelf=setup(bridge)
            shelf.startupRetryLimit=1
            var reads=0
            shelf.concealmentReadOverride = { _,_,_,done in reads += 1;done(nil) }
            shelf.start();shelf.showAll();await pause()
            try check(reads == 1 && !shelf.wantsCollapsed && !shelf.hasDismissal,"Explicit show-all cancels a pending startup retry")
            shelf.stop()
        }
        do {
            let bridge=TestVisibility(), shelf=setup(bridge)
            shelf.startupRetryLimit=1
            let normal=shelf.concealmentReadOverride!
            var ready=false
            shelf.concealmentReadOverride = { d,p,t,done in if ready { normal(d,p,t,done) } else { done(nil) } }
            shelf.start();shelf.observe(.down);ready=true;shelf.observe(.up);await pause()
            try check(shelf.hidden,"An ordinary outside click reschedules startup recovery rather than losing it")
            shelf.stop()
        }
        do {
            let bridge=TestVisibility(), shelf=setup(bridge)
            shelf.concealmentVerifyOverride = { _,_,done in done(false) }
            shelf.start();shelf.concealmentVerifyOverride = { _,_,done in done(true) }
            shelf.hover(inside:true);shelf.hover(inside:false);await pause()
            try check(shelf.hidden && bridge.lists.count == 2,"A fresh bar visit may recover a postflight failure only through a new plan and successful verification")
            shelf.stop()
        }
        do {
            let helper=Process();helper.executableURL=URL(fileURLWithPath:"/bin/sleep");helper.arguments=["5"]
            try helper.run()
            let pid=helper.processIdentifier
            try check(MenuBarOwnerResolver.signingIdentifier(pid)?.isEmpty == false,"A real signed helper without an app bundle exposes a code identity without UI or permission prompts")
            if case .identified(let owner) = MenuBarOwnerResolver.resolve(pid,workspaceBundle:nil) {
                try check(owner.bundle == NSRunningApplication(processIdentifier:pid)?.bundleIdentifier,"Only a genuine registered bundle, not an unrelated signing identifier, may identify a bare process")
            } else if case .unreadable = MenuBarOwnerResolver.resolve(pid,workspaceBundle:nil) {
                try check(true,"A bare signing identifier cannot be invented into a native bundle allowance")
            } else { try check(false,"Live process must not be called exited") }
            if case .identified(let cached) = MenuBarOwnerResolver.resolve(pid,workspaceBundle:"unrelated.cached.bundle") {
                try check(!cached.aliases.contains("unrelated.cached.bundle"),"A live PID cannot inherit an unverified cached bundle name")
            } else { try check(true,"Unregistered live owners stay unresolved rather than inheriting cached names") }
            helper.terminate();helper.waitUntilExit()
            if case .exited = MenuBarOwnerResolver.resolve(pid,workspaceBundle:"stale.bundle") {
                try check(true,"A terminated PID is not revived by cached workspace metadata")
            } else { try check(false,"Exited process state") }
            let stale=MenuBarContainerSnapshot(entries:expanded.entries+[container(333,900)],complete:false)
            let owners=MenuBarResolvedOwners(identities:identities,exited:[333])
            let filtered=owners.removingExited(from:stale)
            try check(!filtered.complete && filtered.entries.count==expanded.entries.count,"Dropping confirmed dead owners never turns a partial snapshot into a complete one")
            try check(MenuBarResolvedOwners(identities:identities,exited:[]).removingExited(from:stale).entries.count==stale.entries.count,"Unresolved live nodes cannot be silently discarded")
        }
        do {
            let bridge=TestVisibility(),shelf=setup(bridge)
            let normal=shelf.concealmentReadOverride!
            var ready=false,reads=0
            shelf.concealmentReadOverride = { d,p,t,done in reads += 1;if ready { normal(d,p,t,done) } else {done(nil)} }
            shelf.start();ready=true;shelf.applicationActivated();await pause()
            try check(shelf.hidden && reads==2,"A genuine application activation recovers when transient ownership metadata becomes readable")
            shelf.applicationActivated();await pause()
            try check(reads==2,"Healthy hidden bars are not scanned on every application activation")
            shelf.stop()
        }
        do {
            let bridge=TestVisibility(),shelf=setup(bridge)
            shelf.concealmentReadOverride = { _,_,_,done in done(nil) }
            shelf.start();shelf.showAll();shelf.applicationActivated();await pause()
            try check(!shelf.wantsCollapsed && bridge.lists.isEmpty,"Application activation never overrides explicit show-all")
            shelf.stop()
        }
        do {
            let root=FileManager.default.temporaryDirectory.appendingPathComponent("native-helper-"+UUID().uuidString)
            let binary=root.appendingPathComponent("Fixture.xpc/Contents/MacOS/Helper")
            try FileManager.default.createDirectory(at:binary.deletingLastPathComponent(),withIntermediateDirectories:true)
            defer { try? FileManager.default.removeItem(at:root) }
            try FileManager.default.copyItem(at:URL(fileURLWithPath:"/bin/sleep"),to:binary)
            let plist=try PropertyListSerialization.data(fromPropertyList:["CFBundleIdentifier":"fixture.native-helper","CFBundleExecutable":"Helper","CFBundlePackageType":"XPC!"],format:.xml,options:0)
            try plist.write(to:root.appendingPathComponent("Fixture.xpc/Contents/Info.plist"))
            let child=Process();child.executableURL=binary;child.arguments=["5"];try child.run()
            let resolution=MenuBarOwnerResolver.resolve(child.processIdentifier,workspaceBundle:nil)
            child.terminate();child.waitUntilExit()
            if case .identified(let identity) = resolution {
                try check(identity.aliases.contains("fixture.native-helper"),"A real .xpc helper resolves its bundle identity without app registration")
                try check(!identity.aliases.contains("com.apple.sleep"),"An unrelated executable signing identifier is not added as a visibility alias")
            } else { try check(false,"Unregistered packaged helper must resolve") }
        }
        try check(concealment(expanded,desired:[b])?.hidden == [a],"Confirmed left-side applications are collected even when absent from stale saved membership")
        let shiftedGhost=MenuBarContainerSnapshot(entries:[container(ownPID,600),container(101,650),container(102,850)],complete:true)
        let retainedGhost=concealment(shiftedGhost,desired:[a],previous:guarded)
        try check(retainedGhost?.hidden == [a] && retainedGhost?.rightAliases.contains(a) == false,"Old coordinates of already-concealed AX nodes cannot erase saved intent as a new right drag")
        let mixed=MenuBarContainerSnapshot(entries:[container(ownPID,750),container(101,900),container(201,650),container(102,1000)],complete:true)
        try check(concealment(mixed,desired:[a],previous:guarded)?.hidden == [a,"right.helper"],"In-place updates retain concealed owners and add newly observed left owners without oscillating between partial groups")
        let freshRight=concealment(shiftedGhost,desired:[a],previous:nil)
        try check(freshRight?.hidden.isEmpty == true && freshRight?.rightAliases.contains(a) == true,"After reveal a genuinely right-side owner still wins over saved intent")
        do {
            let bridge=TestVisibility(),shelf=setup(bridge,saved:[b])
            shelf.concealmentReadOverride = { desired,previous,_,done in done(concealment(expanded,desired:desired,previous:previous)) }
            shelf.start()
            try check(shelf.order == [a] && shelf.hidden,"Every successful fresh plan repairs partial membership from actual positions")
            shelf.stop()
        }
        do {
            let bridge=TestVisibility(),shelf=setup(bridge,saved:[])
            shelf.concealmentReadOverride = { desired,previous,_,done in done(concealment(expanded,desired:desired,previous:previous)) }
            shelf.start()
            try check(shelf.order == [a] && shelf.hidden,"An empty or corrupted saved list does not disable position-based startup discovery")
            shelf.stop()
        }
        do {
            let bridge=TestVisibility(),shelf=setup(bridge,saved:[])
            var reads=0
            shelf.concealmentReadOverride = { _,_,_,done in reads += 1;done(.init(families:[:],allowing:[a,b],rightAliases:[a,b],protected:[])) }
            shelf.start();shelf.observe(.moved);await pause();shelf.observe(.moved);await pause()
            try check(reads == 1 && shelf.wantsCollapsed && !shelf.hasDismissal && bridge.lists.isEmpty,"An empty left region parks discovery until a fresh event rather than scanning every five seconds")
            shelf.stop()
        }
        let own: pid_t = 999
        let primary = CGRect(x:0,y:0,width:1500,height:24)
        let secondary = CGRect(x:1500,y:-240,width:2500,height:30)
        let primaryApple = MenuBarContainer(pid:own,frame:apple,surface:primary,surfaceID:10)
        let secondaryApple = MenuBarContainer(pid:own,frame:CGRect(x:3700,y:-240,width:30,height:30),surface:secondary,surfaceID:20)
        let wechat: pid_t = 103, wechat2: pid_t = 104
        let names: [pid_t:String] = [101:a,102:b,103:"com.tencent.xinWeChat",104:"com.tencent.xinWeChat2"]
        let containers = [primaryApple, secondaryApple,
            MenuBarContainer(pid:wechat,frame:CGRect(x:3780,y:-240,width:24,height:30),surface:secondary,surfaceID:20),
            MenuBarContainer(pid:wechat2,frame:CGRect(x:3650,y:-240,width:24,height:30),surface:secondary,surfaceID:20),
            MenuBarContainer(pid:wechat,frame:CGRect(x:650,y:0,width:24,height:24),surface:primary,surfaceID:10)]
        let snapshot = MenuBarContainerSnapshot(entries:containers,complete:true)
        let secondaryLayout = MenuBarBoundaryReader.layout(snapshot,own:own,names:names,expectedApple:apple,dropPoint:CGPoint(x:3780,y:-225))
        try check(secondaryLayout?.apple == secondaryApple.frame, "Drop display selects its real apple even when AppKit reports the primary apple")
        try check(secondaryLayout.flatMap { MenuBarBoundaryGrouping.order($0,previous:["com.tencent.xinWeChat","com.tencent.xinWeChat2"],running:Set(names.values)) } == ["com.tencent.xinWeChat2"], "WeChat right of the secondary apple stays visible while the other WeChat left stays collected")
        let ambiguous = MenuBarContainerSnapshot(entries:containers+[MenuBarContainer(pid:own,frame:CGRect(x:3600,y:-240,width:30,height:30),surface:secondary,surfaceID:20)],complete:true)
        try check(MenuBarBoundaryReader.layout(ambiguous,own:own,names:names,expectedApple:apple,dropPoint:CGPoint(x:3780,y:-225)) == nil, "Multiple unconfirmed own controls on a secondary display cannot be guessed into an apple boundary")
        try check(MenuBarBoundaryReader.layout(snapshot,own:own,names:names,expectedApple:apple,dropPoint:CGPoint(x:800,y:200)) == nil, "A drop outside confirmed native surfaces cannot classify")
        do {
            let bridge = TestVisibility(), shelf = setup(bridge,saved:[a,b])
            let top = NSScreen.screens.first?.frame.maxY ?? 0
            let mainExpected = CGRect(x:750,y:top-24,width:30,height:24)
            let secondaryTop = top + 240
            shelf.menuBands = { [CGRect(x:0,y:top-40,width:1500,height:40),CGRect(x:1500,y:secondaryTop-46,width:2500,height:46)] }
            shelf.appleFrame = { mainExpected }
            shelf.pointer = { CGPoint(x:3780,y:secondaryTop-15) }
            let right = MenuBarEntry(bundle:b,frame:CGRect(x:3780,y:-240,width:24,height:30),pid:102)
            let left = MenuBarEntry(bundle:a,frame:CGRect(x:3650,y:-240,width:24,height:30),pid:101)
            shelf.boundaryReadOverride = { _,done in done(.init(apple:secondaryApple.frame,entries:[left,right],complete:true)) }
            shelf.start(); shelf.collectLeftOfApple(dropPoint:shelf.pointer())
            try check(shelf.order == [a] && bridge.lists.last?.contains(b) == true && bridge.lists.last?.contains(a) == false, "Committed allow-list restores the previously collected right-side owner on the actual drop display")
            shelf.stop()
        }
        do {
            let bridge = TestVisibility(), shelf = setup(bridge,saved:[a,b])
            shelf.appleFrame = { CGRect(x:750,y:940,width:30,height:24) }
            shelf.pointer = { CGPoint(x:850,y:950) }
            var reads = 0
            shelf.boundaryReadOverride = { _,done in reads += 1; done(nativeLayout([leftA,rightB])) }
            shelf.start()
            shelf.fixtureEvent(.leftMouseDown,at:CGPoint(x:650,y:950),command:true)
            shelf.fixtureEvent(.leftMouseDragged,at:CGPoint(x:850,y:950),command:true)
            await pause()
            shelf.fixtureEvent(.flagsChanged,at:CGPoint(x:850,y:950))
            await pause()
            try check(reads == 1 && shelf.order == [a] && bridge.lists.last?.contains(b) == true, "Command release completes a witnessed native drag even if system tracking omitted mouse-up")
            shelf.fixtureEvent(.leftMouseUp,at:CGPoint(x:850,y:950))
            await pause()
            try check(reads == 1, "Late mouse-up after Command release does not commit a second classification")
            shelf.stop()
        }
        try check(MenuBarBoundaryGrouping.order(layout([leftA, rightB]), previous: [b], running: [a,b]) == [a], "Left-side owners are collected; right-side owners are removed from collection")
        try check(MenuBarBoundaryGrouping.order(layout([leftA, leftB, rightB]), previous: [], running: [a,b]) == [a], "A right-side sibling prevents hiding the whole application")
        try check(MenuBarBoundaryGrouping.order(layout([leftA], complete: false), previous: [b], running: [a,b]) == nil, "Incomplete native geometry never replaces membership")
        let uncertain = MenuBarEntry(bundle: b, frame: leftB.frame, pid: 102, visible: false)
        try check(MenuBarBoundaryGrouping.order(layout([leftA, leftB, uncertain]), previous: [], running: [a,b]) == [a], "Overflow or ambiguous siblings stay visible")
        try check(MenuBarBoundaryGrouping.order(layout([leftA]), previous: ["offline.app"], running: [a,b]) == [a,"offline.app"], "Offline saved owners retain their intent")
        let otherRow = MenuBarEntry(bundle: b, frame: CGRect(x: 700,y:100,width:24,height:24),pid:102)
        try check(MenuBarBoundaryGrouping.order(layout([leftA,otherRow]), previous: [], running: [a,b]) == [a], "Another screen's bar row cannot become a hiding candidate")
        do {
            let bridge = TestVisibility(), shelf = setup(bridge, saved: [])
            shelf.appleFrame = { CGRect(x: 750, y: 940, width: 30, height: 24) }
            var reads = 0
            shelf.boundaryReadOverride = { _, done in reads += 1; done(nativeLayout([leftA,rightB])) }
            shelf.start()
            shelf.observeCommandDrag(.began, at: CGPoint(x:800,y:950), command:false)
            shelf.observeCommandDrag(.moved, at: CGPoint(x:650,y:950), command:false)
            shelf.observeCommandDrag(.ended, at: CGPoint(x:650,y:950), command:false)
            try check(reads == 0, "Ordinary native mouse gestures do not classify or hide icons")
            shelf.pointer = { CGPoint(x:650,y:950) }
            shelf.observeCommandDrag(.began, at: CGPoint(x:800,y:950), command:true)
            shelf.observeCommandDrag(.moved, at: CGPoint(x:650,y:950), command:true)
            shelf.observeCommandDrag(.ended, at: CGPoint(x:650,y:950), command:false)
            try check(reads == 1 && shelf.order == [a] && shelf.hidden, "First Command-drag works from an empty collection and automatically hides the confirmed left side")
            shelf.observe(.moved, at: CGPoint(x:650,y:950))
            try check(shelf.hidden, "An unchanged drop pointer does not instantly reopen collection")
            shelf.pointer = { CGPoint(x:100,y:100) }; shelf.observe(.moved)
            shelf.pointer = { CGPoint(x:650,y:950) }; shelf.observe(.moved)
            try check(!shelf.hidden, "Leaving and reentering re-arms native expansion")
            shelf.collectLeftOfApple(dropPoint: CGPoint(x:-100,y:-75))
            try check(reads == 2 && shelf.order == [a] && shelf.wantsCollapsed && !shelf.hasDismissal, "A response from another display cannot classify or reapply old hiding")
            shelf.stop()
        }
        do {
            let bridge = TestVisibility(), shelf = setup(bridge)
            shelf.appleFrame = { CGRect(x:750,y:940,width:30,height:24) }
            var pending: ((MenuBarBoundaryLayout?) -> Void)?
            shelf.boundaryReadOverride = { _, done in pending = done }
            shelf.start(); shelf.collectLeftOfApple(); shelf.stop(); pending?(nativeLayout([leftB,rightB]))
            try check(shelf.order == [a] && !shelf.hidden, "Cancelled boundary reads cannot modify collection or install a restriction")
        }
        do {
            let bridge = TestVisibility(), shelf = setup(bridge)
            shelf.appleFrame = { CGRect(x:750,y:940,width:30,height:24) }
            shelf.boundaryReadOverride = { _, done in done(nil) }
            shelf.start(); shelf.collectLeftOfApple()
            try check(shelf.order == [a] && !shelf.hidden && shelf.issue != nil, "Unstable geometry preserves saved membership and reports failure")
            shelf.concealmentReadOverride = { _,_,_,done in done(nil) }
            shelf.observe(.moved); await pause(); shelf.environmentChanged(); await pause()
            try check(!shelf.hidden && shelf.wantsCollapsed && !shelf.hasDismissal, "A failed drag cannot apply stale membership while fresh position discovery remains unreadable")
            shelf.stop()
        }
        do {
            let bridge = TestVisibility(), shelf = setup(bridge, saved: [])
            shelf.appleFrame = { CGRect(x:750,y:940,width:30,height:24) }
            var pending: ((MenuBarBoundaryLayout?) -> Void)?
            shelf.boundaryReadOverride = { _, done in pending = done }
            shelf.start(); shelf.collectLeftOfApple(); shelf.observe(.escape); pending?(nativeLayout([leftA,rightB]))
            try check(shelf.order.isEmpty && !shelf.reading && !shelf.hidden, "Escape cancels the first empty-to-collected pending position read")
            shelf.stop()
        }

        do {
            let bridge = TestVisibility()
            let shelf = setup(bridge, saved: [])
            // Use a fresh empty shelf: no inventory, hiding, permission prompt,
            // observer, or window is needed just to enable an empty module.
            var reads = 0
            shelf.readOverride = { _, _ in reads += 1 }; shelf.start()
            try check(!shelf.hidden && !shelf.hasInputMonitor && reads == 0 && bridge.lists.isEmpty, "Empty startup is passive")
            shelf.stop()
        }
        do {
            let bridge = TestVisibility(), shelf = setup(bridge)
            shelf.start()
            try check(shelf.hidden && bridge.lists.count == 1, "Saved membership is restored")
            try check(!bridge.lists[0].contains(a) && bridge.lists[0].contains(b), "Only selected owner is hidden")
            shelf.hover(inside: true)
            try check(!shelf.hidden && bridge.handles[0].invalidations == 1, "Hover releases native concealment without an input relay")
            shelf.pointer = { CGPoint(x: 1300, y: 950) }; shelf.observe(.down); shelf.observe(.up)
            shelf.observe(.down); shelf.observe(.up)
            try check(shelf.interactionHeld && bridge.lists.count == 1, "Consecutive native clicks do not trigger hide or synthetic activations")
            shelf.pointer = { CGPoint(x: 100, y: 100) }; shelf.observe(.moved); await pause()
            try check(!shelf.hidden && !shelf.hasDismissal, "Leaving the bar does not collapse an active native menu")
            shelf.outsideInteractionOverride = { _, receive in receive(101) }; shelf.observe(.up); await pause()
            try check(shelf.interactionHeld && !shelf.hidden, "Interacting with the owning app's popup stays expanded")
            shelf.outsideInteractionOverride = { _, receive in receive(nil) }; shelf.observe(.up); await pause()
            try check(shelf.interactionHeld && !shelf.hidden, "Unknown popup ownership is not guessed closed")
            shelf.outsideInteractionOverride = { _, receive in receive(102) }; shelf.observe(.up); await pause()
            try check(shelf.hidden && !shelf.interactionHeld, "A confirmed outside app interaction allows delayed collapse")
            shelf.stop()
            try check(!shelf.hidden && !shelf.hasInputMonitor && !shelf.hasDismissal, "Disable releases native visibility and observations")
        }
        do {
            let shelf = setup(TestVisibility())
            shelf.start()
            shelf.observe(.down, at: CGPoint(x: -100, y: -95))
            try check(!shelf.hidden && !shelf.interactionHeld, "The secondary display's reveal margin does not lock a title-bar click")
            shelf.observe(.up); await pause()
            try check(shelf.hidden, "Leaving the reveal margin allows normal collapse")
            shelf.stop()
        }
        do {
            let shelf = setup(TestVisibility()), bar = CGPoint(x: -100, y: -75)
            var owners: [(pid_t?) -> Void] = [], windows: [(pid_t?) -> Void] = []
            shelf.beginInteractionOverride = { _, done in owners.append(done) }
            shelf.outsideInteractionOverride = { _, done in windows.append(done) }
            shelf.start()
            shelf.observe(.down, at: bar); shelf.observe(.down, at: bar)
            try check(owners.count == 2, "Each real secondary menu click starts its own probe")
            owners[0](nil); shelf.observe(.up); await pause()
            try check(windows.isEmpty && shelf.interactionHeld, "A stale result cannot release the current pending menu owner probe")
            owners[1](nil); shelf.observe(.up)
            try check(windows.count == 1, "An unresolved menu owner still permits checking a later outside click")
            windows[0](nil); shelf.observe(.moved); await pause()
            try check(shelf.interactionHeld && !shelf.hasDismissal, "Unknown outside clicks and elapsed time never dismiss a possible popup")
            shelf.observe(.up); shelf.observe(.down, at: bar)
            try check(windows.count == 2 && owners.count == 3, "A new menu can be opened while an outside click is being checked")
            windows[1](102)
            try check(shelf.interactionHeld, "An old window confirmation cannot close a newer menu")
            owners[2](nil); shelf.observe(.up)
            try check(windows.count == 3, "The new menu independently checks the next outside click")
            windows[2](102); await pause()
            try check(!shelf.interactionHeld && shelf.hidden, "A confirmed external standard window releases an unresolved menu owner")
            shelf.stop()
        }
        do {
            let shelf = setup(TestVisibility(), saved: []), normal = shelf.concealmentReadOverride!
            var reads = 0
            shelf.concealmentReadOverride = { _, previous, token, done in
                reads += 1
                normal(reads == 1 ? [] : [a], previous, token, done)
            }
            shelf.start()
            shelf.fixtureEvent(.mouseMoved, at: shelf.pointer()); await pause()
            try check(reads == 1 && shelf.order.isEmpty, "An empty inventory does not trigger background scans on desktop movement")
            shelf.pointer = { CGPoint(x: -100, y: -75) }
            shelf.fixtureEvent(.mouseMoved, at: shelf.pointer()); await pause()
            shelf.pointer = { CGPoint(x: 100, y: 100) }
            shelf.fixtureEvent(.mouseMoved, at: shelf.pointer()); await pause()
            try check(reads == 2 && shelf.hidden && shelf.order == [a], "Visiting and leaving another bar rediscovers left items even from an empty order")
            shelf.stop()
        }
        do {
            let bridge = TestVisibility(), shelf = setup(bridge)
            shelf.start(); shelf.pointer = { CGPoint(x: -100, y: -75) }; shelf.observe(.moved)
            try check(!shelf.hidden, "Another display's menu bar also releases restrictions before native interaction")
            shelf.observe(.down); shelf.observe(.escape)
            try check(!shelf.interactionHeld && !shelf.hidden, "Escape preserves the native event while clearing the interaction lease")
            shelf.pointer = { CGPoint(x: 100, y: 100) }; shelf.observe(.moved); await pause()
            try check(shelf.hidden, "Leaving after Escape collapses safely")
            shelf.showAll(); shelf.hover(inside: false); shelf.environmentChanged(); await pause()
            try check(!shelf.hidden && !shelf.wantsCollapsed && !shelf.hasDismissal, "Explicit Show All is not undone by hover or app changes")
            shelf.stop()
        }
        do {
            let bridge = TestVisibility(), shelf = setup(bridge)
            shelf.start(); shelf.readChoices()
            // The pointer may move before the deferred observation executes.
            // Native input is not replayed; only its immutable location is used
            // to protect the menu that the real click has already opened.
            shelf.observe(.down, at: CGPoint(x: 100, y: 950))
            try check(!shelf.hidden && shelf.interactionHeld, "A delayed observation retains the actual click location")
            shelf.setCollected(b, true); await pause()
            try check(shelf.order == [a, b] && !shelf.hidden, "Editing membership does not hide an active native menu")
            shelf.observe(.escape); await pause()
            try check(shelf.hidden && !bridge.lists.last!.contains(b), "New membership applies after interaction finishes")
            shelf.stop()
        }
        do {
            let bridge = TestVisibility(); bridge.automatic = false
            let shelf = setup(bridge); shelf.start(); bridge.completions[0](nil)
            try check(!shelf.hidden && !shelf.busy && shelf.issue != nil, "Rejected native activation fails open")
            let duplicate = bridge.finish(0)
            try check(duplicate.invalidations == 1 && !shelf.hidden, "Duplicate completion cannot install another concealment handle")
            shelf.stop()
        }
        do {
            let bridge = TestVisibility(); bridge.automatic = false
            let shelf = setup(bridge); shelf.start()
            try check(shelf.busy, "Native activation can be pending")
            shelf.hover(inside: true)
            let late = bridge.finish(0)
            try check(!shelf.hidden && !shelf.busy && late.invalidations == 1, "Hover invalidates a late concealment handle")
            shelf.collapse(); shelf.stop()
            let afterStop = bridge.finish(1)
            try check(afterStop.invalidations == 1 && !shelf.hidden, "Stopping cancels outstanding activation")
        }
        do {
            let bridge = TestVisibility(); bridge.automatic = false
            let shelf = setup(bridge); shelf.activationTimeout = 0.01; shelf.start(); await pause()
            try check(!shelf.hidden && !shelf.busy && shelf.issue != nil, "Native timeout fails open")
            let late = bridge.finish(0)
            try check(late.invalidations == 1, "Timeout cannot strand a late system restriction")
            shelf.stop()
        }
        do {
            let bridge = TestVisibility(), shelf = setup(bridge)
            shelf.start(); shelf.readChoices(); shelf.setCollected(b, true)
            try check(shelf.order == [a, b] && defaults.stringArray(forKey: "menuBarShelf.drawerBundles.v1") == [a, b], "Membership persists independently from expanded state")
            try check(!bridge.lists.last!.contains(a) && !bridge.lists.last!.contains(b), "Updated native allowlist reflects collected owners")
            shelf.setCollected(a, false); shelf.setCollected(b, false)
            try check(shelf.order.isEmpty && !shelf.hidden && !shelf.hasInputMonitor, "Removing the final member restores the bar")
            shelf.setCollected("unknown.app", true)
            try check(shelf.order.isEmpty, "Unread unknown owners are never silently concealed")
            shelf.stop()
        }
        do {
            let bridge = TestVisibility(), shelf = setup(bridge)
            shelf.start(); let previous = bridge.handles[0]
            shelf.runningApplications = { [.init(bundle: a, name: "VPN", pid: 101), .init(bundle: b, name: "Chat", pid: 102), .init(bundle: "new.app", name: "New", pid: 103)] }
            shelf.environmentChanged()
            try check(shelf.hidden && previous.invalidations == 1 && bridge.lists.last!.contains("new.app"), "App launch replaces the allowlist while preserving collection")
            shelf.pointer = { CGPoint(x: 100, y: 950) }; shelf.environmentChanged(reset: true)
            try check(!shelf.hidden && !shelf.busy, "Display change/wake does not hide controls under the pointer")
            shelf.stop()
        }
        do {
            let bridge = TestVisibility(), shelf = setup(bridge)
            shelf.permission = { false }; shelf.start()
            try check(!shelf.hidden && bridge.lists.isEmpty && shelf.issue != nil, "Missing accessibility permission preserves native controls")
            shelf.stop()
        }
        do {
            let bridge = TestVisibility(); bridge.available = false
            let shelf = setup(bridge); shelf.start()
            try check(!shelf.hidden && bridge.lists.isEmpty, "Unavailable private API fails open")
            shelf.stop()
        }
        do {
            let bridge = TestVisibility(), shelf = setup(bridge)
            var complete: (([MenuBarEntry]) -> Void)?
            shelf.readOverride = { _, receive in complete = receive }
            shelf.start(); shelf.readChoices(); shelf.stop()
            complete?([.init(bundle: b, frame: .zero)])
            try check(!shelf.reading && shelf.choices.map(\.bundle) == [a], "Stopped inventory cannot repopulate settings; configured membership is preserved")
        }
        for _ in 0..<20 {
            weak var released: MenuBarNativeShelf?
            autoreleasepool { let shelf = setup(TestVisibility()); released = shelf; shelf.start(); shelf.stop() }
            try check(released == nil, "Repeated enable/disable releases the controller")
        }
        print("PASS native menu-bar visibility lifecycle: \(assertions) assertions; no app/window launch or real input")
    }
}
