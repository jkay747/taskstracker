import SwiftUI

/// Twelve ways to get unstuck, for when a problem has you going in circles.
/// Ideas from Benjamin Bargetzi's "12 Ways to Rewire Your Brain"; the wording is our own.
struct StuckStep: Identifiable {
    let id: Int
    let title: String
    let detail: String
    let symbol: String
}

enum StuckGuide {
    static let windowTitle = "When You're Stuck"
    static let credit = "Based on Benjamin Bargetzi's 12 Ways to Rewire Your Brain"

    static let steps: [StuckStep] = [
        StuckStep(id: 1, title: "Catch the Negative Thought",
                  detail: "Notice the \"this is impossible\" voice. Swap it for something truer, like \"I haven't figured it out yet.\"",
                  symbol: "bubble.left.and.exclamationmark.bubble.right"),
        StuckStep(id: 2, title: "Start Tiny",
                  detail: "Shrink the next step until it's almost too easy, then do it. Momentum beats willpower.",
                  symbol: "shoeprints.fill"),
        StuckStep(id: 3, title: "Pause and Breathe",
                  detail: "Take one mindful minute. A calmer mind notices options a stressed one misses.",
                  symbol: "wind"),
        StuckStep(id: 4, title: "Sleep on It",
                  detail: "Rested brains solve problems; tired ones loop. If it's late, park it until morning.",
                  symbol: "bed.double.fill"),
        StuckStep(id: 5, title: "Reframe It",
                  detail: "Ask what this obstacle could teach you, or what it makes possible that wasn't before.",
                  symbol: "arrow.triangle.2.circlepath"),
        StuckStep(id: 6, title: "Move Your Body",
                  detail: "Walk, ride, stretch. Exercise feeds the brain and shakes loose new ideas.",
                  symbol: "figure.outdoor.cycle"),
        StuckStep(id: 7, title: "Count a Small Win",
                  detail: "Name one thing that's already working. Progress you notice fuels more progress.",
                  symbol: "star.fill"),
        StuckStep(id: 8, title: "Check Your Stress",
                  detail: "Is stress doing the thinking? Step away, calm down, then come back to it.",
                  symbol: "waveform.path.ecg"),
        StuckStep(id: 9, title: "Learn Something New",
                  detail: "Read, watch, or ask someone who has solved it. Fresh input makes new connections.",
                  symbol: "book.fill"),
        StuckStep(id: 10, title: "Get Clear on the Goal",
                  detail: "Write down what \"done\" looks like. A clear target focuses your energy.",
                  symbol: "scope"),
        StuckStep(id: 11, title: "Talk to Good People",
                  detail: "Bring it to someone positive. The people around you shape how you think.",
                  symbol: "person.2.fill"),
        StuckStep(id: 12, title: "Give It Time",
                  detail: "Some problems just need patience. Keep showing up; the answer will come.",
                  symbol: "hourglass"),
    ]

    /// Soft lavender, coral, butter and sage, repeating along the path.
    static func tint(for step: StuckStep) -> Color {
        [Color(red: 0.55, green: 0.45, blue: 0.85),
         Color(red: 0.90, green: 0.45, blue: 0.38),
         Color(red: 0.85, green: 0.65, blue: 0.15),
         Color(red: 0.35, green: 0.62, blue: 0.40)][(step.id - 1) % 4]
    }
}

struct StuckView: View {
    static let windowID = "stuck"

    @State private var picked: Int?
    #if os(macOS)
    @AppStorage("stuck.keepOnTop") private var keepOnTop = true
    #else
    @Environment(\.dismiss) private var dismiss
    #endif

    var body: some View {
        #if os(macOS)
        content
            .frame(minWidth: 520, minHeight: 420)
            .background(FloatingWindow(floating: keepOnTop))
        #else
        NavigationStack {
            content
                .navigationTitle(StuckGuide.windowTitle)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                }
        }
        #endif
    }

    private var content: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header(proxy)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), spacing: 12)], spacing: 12) {
                        ForEach(StuckGuide.steps) { step in
                            card(step).id(step.id)
                        }
                    }
                    Text(StuckGuide.credit)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 4)
                }
                .padding(20)
            }
        }
    }

    private func header(_ proxy: ScrollViewProxy) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Stuck on a problem?").font(.title2.bold())
                Text("Try one of these. Any one is a good place to start.")
                    .foregroundStyle(.secondary)
            }
            Spacer()
            #if os(macOS)
            Toggle("Keep on Top", isOn: $keepOnTop)
                .toggleStyle(.checkbox)
                .help("Keep this window above your other windows while you work")
            #endif
            Button {
                var next = Int.random(in: 1...StuckGuide.steps.count)
                while next == picked { next = Int.random(in: 1...StuckGuide.steps.count) }
                withAnimation(.spring(duration: 0.35)) { picked = next }
                withAnimation { proxy.scrollTo(next, anchor: .center) }
            } label: {
                Label("Pick One for Me", systemImage: "dice")
            }
            .buttonStyle(.borderedProminent)
        }
    }

    private func card(_ step: StuckStep) -> some View {
        let tint = StuckGuide.tint(for: step)
        let isPicked = picked == step.id
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Text("\(step.id)")
                    .font(.headline.monospacedDigit())
                    .foregroundStyle(.white)
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(tint))
                Text(step.title)
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Image(systemName: step.symbol)
                    .font(.title3)
                    .foregroundStyle(tint)
            }
            Text(step.detail)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 120, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(tint.opacity(isPicked ? 0.28 : 0.12)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(tint.opacity(isPicked ? 0.9 : 0.25), lineWidth: isPicked ? 2.5 : 1))
        .scaleEffect(isPicked ? 1.03 : 1)
        .contentShape(Rectangle())
        .onTapGesture { withAnimation(.spring(duration: 0.3)) { picked = isPicked ? nil : step.id } }
    }
}

#if os(macOS)
/// Keeps the hosting window above other apps' windows (macOS 14 has no SwiftUI modifier for it).
private struct FloatingWindow: NSViewRepresentable {
    let floating: Bool

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        DispatchQueue.main.async {
            guard let window = view.window else { return }
            window.level = floating ? .floating : .normal
            window.collectionBehavior.insert(.fullScreenAuxiliary)
        }
    }
}
#endif
