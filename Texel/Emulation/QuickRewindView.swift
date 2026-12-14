import Combine
import GameController
import SwiftUI

/// A paused game frame and a filmstrip of the checkpoints the player can return to.
struct QuickRewindView: View {
    let session: EmulatorSession
    let hingeClosed: Bool?
    let partiallyOpen: Bool
    /// Moments back from now to open at (test hook; normally 0).
    var startBack = 0
    /// Called once with the seconds rewound, or nil when cancelled. The caller resumes the game.
    let onFinish: (Double?) -> Void

    @Environment(ControllerManager.self) private var pad
    /// The checkpoints and "now" as they were when rewind opened, and the one picked. Only the player moves it.
    @State private var timeline = QuickRewindTimeline(entries: [], openedAt: 0)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false
    @State private var holdInput = RewindHoldInput(atOpen: nil)
    /// -1 rewinding, 1 going forward, 0 still.
    @State private var direction = 0
    @State private var holdBegan: Date?
    @State private var carried = 0.0
    @State private var restoreFailed = false
    @State private var closing = false

    private let tick = Timer.publish(every: 1.0 / 60, on: .main, in: .common).autoconnect()

    private var entries: [RewindHistory.Entry] { timeline.entries }
    private var current: RewindHistory.Entry? { timeline.current }
    private var secondsBack: Double { timeline.secondsBack }
    private var span: Double { timeline.span }
    private var atPresent: Bool { timeline.atPresent }
    private var position: Double { timeline.position }
    private var aspect: CGFloat { max(1, session.frameSize.width) / max(1, session.frameSize.height) }

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let duo = DuoSkinLayout(geometry: geo, hingeClosed: hingeClosed, partiallyOpen: partiallyOpen)
            if duo.display == .inner, size.width > size.height {
                unfoldedLandscape(in: size)
            } else if let screen = duo.screen, let panel = duo.controls {
                picture(in: screen.size)
                    .position(x: screen.midX, y: screen.midY)
                transport(in: panel.size)
                    .position(x: panel.midX, y: panel.midY)
            } else if size.width > size.height {
                HStack(spacing: 0) {
                    picture(in: CGSize(width: size.width * 0.50, height: size.height))
                    transport(in: CGSize(width: size.width * 0.50, height: size.height))
                }
            } else {
                VStack(spacing: 0) {
                    picture(in: CGSize(width: size.width, height: size.height * 0.50))
                    transport(in: CGSize(width: size.width, height: size.height * 0.50))
                }
            }
        }
        .background {
            // Only the window determines layout. The overscan of a wide, blurred frame stays in the backdrop.
            Theme.graphite.overlay {
                if let image = entries.last?.image {
                    Image(decorative: image, scale: 1).resizable().scaledToFill()
                        .blur(radius: 46).opacity(0.23)
                }
            }
            .clipped().ignoresSafeArea()
        }
        .foregroundStyle(.white)
        .alert("Couldn’t restore that moment", isPresented: $restoreFailed) { Button("OK") {} }
        .onAppear(perform: open)
        .onDisappear { pad.pop("quickRewind") }
        .onReceive(tick) { _ in step() }
    }

    /// With the inner display flat, the entire bottom edge is available for the filmstrip.
    private func unfoldedLandscape(in size: CGSize) -> some View {
        let gutter = min(44, size.width * 0.055)
        let actionsWidth = min(380, size.width * 0.50)
        return VStack(spacing: 6) {
            GeometryReader { preview in picture(in: preview.size) }
            if !entries.isEmpty {
                timeline(height: min(148, max(78, size.height * 0.21)), gutter: gutter)
            }
            HStack(spacing: 12) {
                heading(spread: false)
                Spacer(minLength: 0)
                actions(width: actionsWidth).frame(width: actionsWidth)
            }
            .padding(.horizontal, gutter)
        }
        .padding(.bottom, 12)
        .frame(width: size.width, height: size.height)
    }

    private func picture(in size: CGSize) -> some View {
        let margin = min(24, size.width * 0.045)
        let width = max(0, min(size.width - 2 * margin, (size.height - 2 * margin) * aspect))
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return ZStack {
            Theme.graphite
            if let image = current?.image {
                Image(decorative: image, scale: 1)
                    .interpolation(session.frameSize.width <= 320 ? .none : .high)
                    .resizable().aspectRatio(aspect, contentMode: .fit)
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "clock.arrow.circlepath").font(.title2)
                    Text(current != nil ? "Preview unavailable" : session.history.isUnavailable
                         ? "Rewind isn’t available for this console yet." : "Play a little longer to build rewind history.")
                        .font(.callout).multilineTextAlignment(.center)
                }
                .foregroundStyle(.white.opacity(0.8)).padding()
            }
        }
        .frame(width: width, height: width / aspect)
        .clipShape(shape)
        .overlay(shape.strokeBorder(.white.opacity(0.19), lineWidth: 1))
        .shadow(color: .black.opacity(0.45), radius: 14, y: 6)
        .scaleEffect(shown || reduceMotion ? 1 : 1.04)
        .opacity(shown ? 1 : 0)
        .frame(width: size.width, height: size.height)
    }

    private func transport(in size: CGSize) -> some View {
        let gutter = min(40, max(14, size.width * 0.055))
        let controlsWidth = min(540, max(0, size.width - 2 * gutter))
        let reelHeight = min(160, max(56, min(size.width * 0.25, size.height * 0.34)))
        let controls = VStack(spacing: size.height < 300 ? 8 : 16) {
            heading(spread: true).padding(.horizontal, gutter)
            if !entries.isEmpty { timeline(height: reelHeight, gutter: gutter) }
            actions(width: controlsWidth).frame(width: controlsWidth)
        }
        .frame(width: size.width)
        return ViewThatFits(in: .vertical) {
            controls.fixedSize(horizontal: false, vertical: true)
            ScrollView { controls }.scrollIndicators(.hidden)
        }
        .frame(width: size.width, height: size.height)
    }

    private func heading(spread: Bool) -> some View {
        HStack(spacing: 9) {
            Image(systemName: "backward.fill").font(.system(size: 15, weight: .heavy))
                .foregroundStyle(Theme.brand)
            Text("Rewind").font(Theme.display(22))
            if spread { Spacer(minLength: 4) }
            Text(atPresent ? "Now".localized : String(format: "−%.1f s", secondsBack))
                .font(Theme.mono(16, weight: .semibold)).foregroundStyle(Theme.v)
        }
    }

    private func timeline(height: CGFloat, gutter: CGFloat) -> some View {
        VStack(spacing: 0) {
            RewindFilmstrip(entries: entries, index: $timeline.index, aspect: aspect,
                            pixelArt: session.frameSize.width <= 320)
                .frame(height: height)
            timeRuler.padding(.horizontal, gutter)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Rewind position")
        .accessibilityValue(atPresent ? "Now".localized : String(format: "%.1f seconds back".localized, secondsBack))
        .accessibilityAdjustableAction { change in
            switch change {
            case .increment: move(1)
            case .decrement: move(-1)
            @unknown default: break
            }
        }
    }

    /// A separate time ruler lets a finger cross the whole buffer in a single sweep.
    private var timeRuler: some View {
        GeometryReader { geo in
            let width = max(0, geo.size.width - 10)
            let amount = width * position
            VStack(spacing: 0) {
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.18)).frame(height: 3)
                    Capsule().fill(Theme.brand).frame(width: amount, height: 3)
                    Circle().fill(.white).frame(width: 9, height: 9).offset(x: amount - 4.5)
                }
                .frame(width: width).frame(maxHeight: .infinity)
                HStack {
                    Text(String(format: span < 1 ? "−%.1f s" : "−%.0f s", span))
                    Spacer()
                    Text("Now")
                }
                .font(Theme.mono(11, weight: .medium)).foregroundStyle(.white.opacity(0.70))
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                scrub(to: (drag.location.x - 5) / max(1, width))
            })
        }
        .frame(height: 44)
        // Time runs left to right, as on a video scrubber, in every language.
        .environment(\.layoutDirection, .leftToRight)
    }

    private func actions(width: CGFloat) -> some View {
        let hints = pad.isConnected && width >= 345
        return HStack(spacing: width < 345 ? 5 : 8) {
            HStack(spacing: width < 345 ? 5 : 8) {
                holdButton("backward.fill", label: "Hold to rewind", way: -1)
                holdButton("forward.fill", label: "Hold to go forward", way: 1)
            }
            .environment(\.layoutDirection, .leftToRight)
            Button { finish(play: true) } label: {
                HStack(spacing: 6) {
                    if hints { keycap(pad.confirmSymbol) }
                    Text(atPresent ? "Resume" : "Play from here")
                        .font(Theme.display(15, weight: .bold)).lineLimit(1).minimumScaleFactor(0.8)
                }
                .padding(.horizontal, 6).frame(maxWidth: .infinity).frame(height: 44)
                .background(Theme.brand, in: Capsule())
            }
            .accessibilityLabel(atPresent ? "Resume" : "Play from here")
            Button { finish(play: false) } label: {
                HStack(spacing: 6) {
                    if hints { keycap(pad.backSymbol) }
                    if width >= 260 { Text("Cancel").font(Theme.display(14, weight: .semibold)) }
                    else { Image(systemName: "xmark") }
                }
                .padding(.horizontal, 8).frame(minWidth: 44, minHeight: 44)
                .contentShape(Capsule())
            }
            .accessibilityLabel("Cancel")
        }
        .buttonStyle(.plain)
    }

    private func keycap(_ symbol: String) -> some View {
        Image(systemName: symbol).font(.system(size: 16, weight: .semibold))
            .frame(width: 18).accessibilityHidden(true)
    }

    private func holdButton(_ symbol: String, label: String, way: Int) -> some View {
        Image(systemName: symbol).font(.system(size: 14, weight: .bold))
            .frame(width: 44, height: 44)
            .background(.white.opacity(direction == way ? 0.22 : 0.08), in: Circle())
            .contentShape(Circle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { _ in if direction != way { startHold(way, touch: true) } }
                .onEnded { _ in stopHold() })
            .accessibilityLabel(label.localized).accessibilityAddTraits(.isButton)
            .accessibilityAction { move(way) }
            .disabled(entries.count < 2)
    }

    // MARK: Behaviour

    private func open() {
        // Whatever the controller already holds (the L2 + R2 shortcut, a shoulder from the game) waits for a release.
        holdInput = RewindHoldInput(atOpen: heldButtons())
        // The game is paused: the list and "now" are taken once and don't follow later frames or history.
        timeline = QuickRewindTimeline(entries: session.history.snapshot(), openedAt: session.rewindTime, startBack: startBack)
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-confirmQuickRewind") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { finish(play: true) }
        }
        #endif
        withAnimation(.spring(response: 0.42, dampingFraction: 0.82)) { shown = true }
        pad.push("quickRewind") { command in
            switch command {
            case .confirm: finish(play: true)
            case .back: finish(play: false)
            case .left: move(-1)
            case .right: move(1)
            default: break
            }
        }
    }

    /// Runs every display frame: reads held controller buttons and moves while a direction is held.
    private func step() {
        let held = holdInput.direction(heldButtons())
        if held != 0, held != direction { startHold(held, touch: false) }
        if held == 0, direction != 0, holdBegan != nil, touchHold == false { stopHold() }
        guard direction != 0, let began = holdBegan else { return }
        // Starts at 8 moments a second and speeds up to 40 after a second and a half of holding.
        let rate = min(8 + Date().timeIntervalSince(began) * 22, 40)
        carried += rate / 60
        let whole = Int(carried)
        if whole > 0 {
            carried -= Double(whole)
            move(direction * whole, animated: false)
        }
    }

    /// True while the hold came from a finger, so a resting controller doesn't cancel it.
    @State private var touchHold = false

    private func startHold(_ way: Int, touch: Bool) {
        touchHold = touch
        direction = way
        holdBegan = Date()
        carried = 0
        move(way, animated: false)
    }

    private func stopHold() {
        direction = 0
        holdBegan = nil
        touchHold = false
    }

    /// The shoulders and triggers of the controller that drives Texel's screens (the one the shortcut came from).
    /// D-pad and stick steps arrive through the navigation handler instead.
    private func heldButtons() -> RewindHoldInput.Buttons? {
        guard let gamepad = pad.navigationGamepad ?? (GCController.current ?? GCController.controllers().first)?.extendedGamepad
        else { return nil }
        return .init(leftShoulder: gamepad.leftShoulder.isPressed, rightShoulder: gamepad.rightShoulder.isPressed,
                     leftTrigger: gamepad.leftTrigger.value, rightTrigger: gamepad.rightTrigger.value)
    }

    private func move(_ steps: Int, animated: Bool = true) {
        let target = timeline.index(moving: steps)
        guard target != timeline.index else { return }
        if animated {
            withAnimation(.snappy(duration: 0.15)) { timeline.index = target }
        } else {
            timeline.index = target
        }
    }

    private func scrub(to fraction: CGFloat) {
        timeline.index = timeline.index(at: Double(fraction))
    }

    private func finish(play: Bool) {
        guard !closing, !restoreFailed else { return }
        stopHold()
        guard play, let current, !atPresent else {
            close(nil)
            return
        }
        let seconds = secondsBack
        if session.rewind(to: current) {
            #if DEBUG
            NSLog("texel-emu rewound %.2fs to frame %d", seconds, current.frame)
            #endif
            close(seconds)
        } else {
            restoreFailed = true
        }
    }

    private func close(_ seconds: Double?) {
        closing = true
        withAnimation(.easeIn(duration: 0.16)) { shown = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) { onFinish(seconds) }
    }
}

/// What quick rewind shows: the checkpoints taken when it opened, "now" (the game's time then) and the one picked.
/// Nothing here follows the game, which stays paused while rewind is open, so only the player moves the selection.
struct QuickRewindTimeline {
    let entries: [RewindHistory.Entry]
    let openedAt: Double
    var index: Int

    init(entries: [RewindHistory.Entry], openedAt: Double, startBack: Int = 0) {
        self.entries = entries
        self.openedAt = openedAt
        index = max(entries.count - 1 - startBack, 0)
    }

    var current: RewindHistory.Entry? { entries.indices.contains(index) ? entries[index] : nil }
    var secondsBack: Double { current.map { max(0, openedAt - $0.time) } ?? 0 }
    var span: Double { entries.first.map { max(0, openedAt - $0.time) } ?? 0 }
    var atPresent: Bool { entries.isEmpty || (index == entries.count - 1 && secondsBack <= 0.4) }
    /// Where the ruler's knob sits, 0 at the oldest checkpoint and 1 at now.
    var position: Double { atPresent || span == 0 ? 1 : max(0, min(1, 1 - secondsBack / span)) }

    /// The selection `steps` moments later (negative: earlier), kept inside the list.
    func index(moving steps: Int) -> Int {
        guard !entries.isEmpty else { return index }
        return min(max(index + steps, 0), entries.count - 1)
    }

    /// The checkpoint nearest a point on the ruler, 0 the oldest and 1 now.
    func index(at fraction: Double) -> Int {
        guard !entries.isEmpty else { return index }
        let wantedTime = openedAt - (1 - max(0, min(1, fraction))) * span
        return entries.indices.min { abs(entries[$0].time - wantedTime) < abs(entries[$1].time - wantedTime) } ?? index
    }
}

/// The controller buttons quick rewind reads every frame: L1 or L2 holds back, R1 or R2 forward.
/// Anything already held when rewind opens (the L2 + R2 shortcut, a shoulder pressed in the game) is ignored until all
/// of them are let go, and a trigger counts only past half its travel, so a resting or worn trigger can't move it.
struct RewindHoldInput {
    struct Buttons {
        var leftShoulder = false
        var rightShoulder = false
        var leftTrigger: Float = 0
        var rightTrigger: Float = 0
    }

    static let triggerPress: Float = 0.5
    private(set) var waitingForRelease: Bool

    init(atOpen buttons: Buttons?) {
        waitingForRelease = buttons.map { Self.way($0) != (false, false) } ?? false
    }

    /// -1 back, 1 forward, 0 neither (or both).
    mutating func direction(_ buttons: Buttons?) -> Int {
        let (back, forward) = buttons.map(Self.way) ?? (false, false)
        if waitingForRelease {
            if back || forward { return 0 }
            waitingForRelease = false
        }
        return back == forward ? 0 : (back ? -1 : 1)
    }

    private static func way(_ buttons: Buttons) -> (Bool, Bool) {
        (buttons.leftShoulder || buttons.leftTrigger >= triggerPress, buttons.rightShoulder || buttons.rightTrigger >= triggerPress)
    }
}

/// Only checkpoints that intersect the screen are drawn. Both ends of a long reel stop inside the viewport.
struct RewindFilmstripLayout {
    let cardWidth: CGFloat
    let stride: CGFloat
    let firstCenter: CGFloat
    let visible: Range<Int>

    init(size: CGSize, aspect: CGFloat, count: Int, selection: CGFloat) {
        let height = max(1, size.height - 8)
        let idealStride = height * min(1.78, max(1.15, aspect)) + 7
        // Show part of a neighbor at each edge while keeping the selected frame centered.
        let pairs = max(1, ((size.width / idealStride - 0.65) / 2).rounded())
        cardWidth = max(1, size.width / (2 * pairs + 0.65) - 7)
        stride = cardWidth + 7
        let total = CGFloat(max(0, count - 1)) * stride + cardWidth
        let inset = min(22, size.width * 0.035)
        if total + 2 * inset <= size.width {
            firstCenter = (size.width - total + cardWidth) / 2
        } else {
            let start = inset + cardWidth / 2
            let end = size.width - inset - total + cardWidth / 2
            firstCenter = max(end, min(start, size.width / 2 - selection * stride))
        }
        let first = max(0, Int(ceil((-cardWidth / 2 - firstCenter) / stride)))
        let last = min(count, Int(floor((size.width + cardWidth / 2 - firstCenter) / stride)) + 1)
        visible = first..<max(first, last)
    }

    func center(of index: Int) -> CGFloat { firstCenter + CGFloat(index) * stride }

    func nearest(to x: CGFloat) -> Int? {
        guard !visible.isEmpty else { return nil }
        let tapped = Int(((x - firstCenter) / stride).rounded())
        return max(visible.lowerBound, min(visible.upperBound - 1, tapped))
    }
}

private struct RewindFilmstrip: View {
    let entries: [RewindHistory.Entry]
    @Binding var index: Int
    let aspect: CGFloat
    let pixelArt: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dragStart: Int?
    @State private var dragPosition: CGFloat?

    var body: some View {
        GeometryReader { geo in
            let reel = RewindFilmstripLayout(size: geo.size, aspect: aspect, count: entries.count,
                                            selection: dragPosition ?? CGFloat(index))
            ZStack(alignment: .topLeading) {
                ForEach(reel.visible, id: \.self) { moment in
                    let selected = moment == index
                    let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
                    ZStack {
                        Color.black
                        if let image = entries[moment].image {
                            Image(decorative: image, scale: 1)
                                .interpolation(pixelArt ? .none : .high)
                                .resizable().aspectRatio(aspect, contentMode: .fit)
                        } else {
                            Image(systemName: "photo").foregroundStyle(.secondary)
                        }
                    }
                    .frame(width: reel.cardWidth, height: max(1, geo.size.height - 8))
                    .clipShape(shape)
                    .overlay(shape.strokeBorder(selected ? AnyShapeStyle(Theme.brand) : AnyShapeStyle(.white.opacity(0.18)),
                                                lineWidth: selected ? 3 : 1))
                    .scaleEffect(selected ? 1 : 0.94)
                    .opacity(selected ? 1 : 0.76)
                    .position(x: reel.center(of: moment), y: geo.size.height / 2)
                    .transition(.identity)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped().contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in
                    if dragStart == nil { dragStart = index }
                    guard let start = dragStart, dragPosition != nil || abs(value.translation.width) > 4 else { return }
                    let position = CGFloat(start) - value.translation.width / reel.stride
                    let bounded = min(CGFloat(entries.count - 1), max(0, position))
                    dragPosition = bounded
                    index = Int(bounded.rounded())
                }
                .onEnded { value in
                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.18)) {
                        if dragPosition == nil, let tapped = reel.nearest(to: value.location.x) { index = tapped }
                        dragPosition = nil
                    }
                    dragStart = nil
                })
        }
        // Older moments on the left, as on a video timeline, in every language.
        .environment(\.layoutDirection, .leftToRight)
    }
}
