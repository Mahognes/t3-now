import SwiftUI

func elapsed(_ from: Date?, _ now: Date) -> String {
    guard let from else { return "" }
    let s = max(0, Int(now.timeIntervalSince(from)))
    if s < 60 { return tr("just now", "nå nettopp") }
    if s < 3600 { return "\(s / 60) min" }
    if s < 86400 { return "\(s / 3600) " + tr("h", "t") }
    return "\(s / 86400) d"
}

/// Shared look of a clickable thread row.
struct ThreadButton<Content: View>: View {
    let id: String
    let time: String
    var dot: Color = .clear
    var ring = false
    var padding: CGFloat = 7
    @ViewBuilder let content: Content
    @StateObject private var hover = Hover()
    final class Hover: ObservableObject { @Published var on = false }

    var body: some View {
        Button { openThread(id) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Circle().strokeBorder(dot, lineWidth: ring ? 2 : 4).frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 2) { content }
                Spacer(minLength: 8)
                Text(time).font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10).padding(.vertical, padding)
            .background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(hover.on ? 0.08 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hover.on = $0 }
    }
}

struct RowView: View {
    let row: Row
    let now: Date
    var color: Color {
        switch row.state { case .needsYou: .orange; case .working: .green; case .background: .teal; case .queued: .gray }
    }
    var note: String? {
        switch row.state {
        case .needsYou: tr("Needs an answer or approval", "Trenger svar eller godkjenning")
        case .background: tr("Waiting for a background task", "Venter på en jobb i bakgrunnen")
        case .queued: tr("Queued", "I kø")
        case .working: nil
        }
    }
    var detail: String {
        guard row.helpers > 0 else { return row.detail }
        let word = row.helpers == 1 ? tr("subagent", "hjelper") : tr("subagents", "hjelpere")
        return "\(row.detail) · \(row.helpers) \(word)"
    }
    var body: some View {
        ThreadButton(id: row.id, time: elapsed(row.since, now), dot: color) {
            Text(row.title).font(.system(size: 13, weight: .medium)).lineLimit(2)
            if let note { Text(note).font(.system(size: 11, weight: .medium)).foregroundStyle(color) }
            Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
        }
        .help(tr("Open the thread in T3 Code", "Åpne tråden i T3 Code"))
    }
}

struct TalkView: View {
    let talk: Talk
    let now: Date
    var onHide: (() -> Void)?   // set for questions
    var asks: Bool { onHide != nil }
    var said: String { tr("You: ", "Du: ") + talk.text }
    var body: some View {
        ThreadButton(id: talk.id, time: elapsed(talk.at, now), dot: asks ? .orange : .clear, ring: true, padding: asks ? 7 : 5) {
            Text(talk.title).font(.system(size: 13, weight: .medium)).lineLimit(asks ? 2 : 1)
            if !talk.text.isEmpty {
                Text(asks ? talk.text : said).font(.system(size: 11))
                    .foregroundStyle(asks ? Color.orange : .secondary).lineLimit(asks ? 3 : 1)
            }
        }
        .help(asks ? tr("Open the thread in T3 Code. Right-click to hide the question.", "Åpne tråden i T3 Code. Høyreklikk for å skjule spørsmålet.")
                   : "\(talk.place)\n\(said)")
        .contextMenu {
            Button(tr("Open thread", "Åpne tråden")) { openThread(talk.id) }
            if let onHide { Button(tr("Hide this question", "Skjul dette spørsmålet"), action: onHide) }
        }
    }
}

struct ListView: View {
    @ObservedObject var model: Model
    var body: some View {
        TimelineView(.periodic(from: .now, by: 15)) { ctx in
            ScrollView {
                VStack(alignment: .leading, spacing: 2) { content(ctx.date) }.padding(6)
            }
            .frame(width: 340).frame(maxHeight: 700)
        }
        .fixedSize(horizontal: false, vertical: true)
        .focusEffectDisabled()
    }
    @ViewBuilder func content(_ now: Date) -> some View {
        switch model.snap {
        case .closed: message(tr("T3 Code is not open", "T3 Code er ikke åpen"))
        case .failed(let m): message(m)
        case .rows:
            let asks = model.asking, questions = model.questions, work = model.working
            header(tr("Waiting for you", "Venter på svar"), asks.count + questions.count)
            if asks.isEmpty && questions.isEmpty { message(tr("Nothing needs you", "Ingen venter på deg")) }
            ForEach(asks) { RowView(row: $0, now: now) }
            ForEach(questions) { t in TalkView(talk: t, now: now) { model.hide(t) } }
            HStack(alignment: .lastTextBaseline) {
                header(tr("Working now", "Jobber nå"), work.count)
                Spacer()
                WakeButton(model: model)
            }
            WakeResult(model: model)
            if work.isEmpty { message(tr("No threads are working", "Ingen tråder jobber nå")) }
            ForEach(work) { RowView(row: $0, now: now) }
        }
        let recent = model.recent
        if !recent.isEmpty {
            Button { model.folded.toggle() } label: {
                HStack(spacing: 4) {
                    header(tr("Recently talked to", "Snakket med sist"), 0)
                    Image(systemName: model.folded ? "chevron.right" : "chevron.down")
                        .font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary).padding(.top, 8)
                    Spacer()
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            if !model.folded {
                ForEach(recent.prefix(model.showMore ? 60 : 6)) { TalkView(talk: $0, now: now) }
                if recent.count > 6 {
                    Button(model.showMore ? tr("Show fewer", "Vis færre") : tr("Show more", "Vis flere")) { model.showMore.toggle() }
                        .buttonStyle(.link).font(.system(size: 11)).padding(.leading, 28).padding(.vertical, 4)
                }
            }
        }
    }
    func header(_ t: String, _ n: Int) -> some View {
        Text(n > 0 ? "\(t) · \(n)" : t).font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary).padding(.leading, 10).padding(.top, 8).padding(.bottom, 2)
    }
    func message(_ m: String) -> some View {
        Text(m).font(.system(size: 12)).foregroundStyle(.tertiary).padding(.leading, 28).padding(.vertical, 4)
    }
}

/// Asks idle threads that still have work of their own to get going again.
struct WakeButton: View {
    @ObservedObject var model: Model
    var body: some View {
        Button { model.wakeUp() } label: {
            HStack(spacing: 5) {
                if model.wake == .checking { ProgressView().controlSize(.mini) }
                Text(model.wake == .checking ? tr("CHECKING …", "SJEKKER …") : tr("WHY AREN'T YOU WORKING?", "HVORFOR JOBBER DU IKKE NÅ?"))
                    .font(.system(size: 9.5, weight: .heavy)).tracking(0.3)
            }
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(Capsule().fill(Color.accentColor.opacity(model.wake == .checking ? 0.08 : 0.16)))
            .foregroundStyle(Color.accentColor)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain).disabled(model.wake == .checking).padding(.trailing, 8)
        .help(tr("Finds threads that stopped although they have work of their own left, and asks them to go on. At most \(Wake.most) at a time.",
                 "Finner tråder som har stoppet selv om de har noe eget igjen å gjøre, og ber dem fortsette. Høyst \(Wake.most) om gangen."))
    }
}

struct WakeResult: View {
    @ObservedObject var model: Model
    var body: some View {
        switch model.wake {
        case .idle, .checking: EmptyView()
        case .failed(let m): note(m, .orange)
        case .done(let woken, let skipped, let failed):
            note(woken.isEmpty ? tr("Nobody has work of their own left", "Ingen har noe eget igjen å gjøre")
                               : tr("Got \(woken.count) going again:", "Satte i gang \(woken.count):"), .secondary)
            ForEach(woken) { w in
                ThreadButton(id: w.id, time: "", dot: .green, ring: true, padding: 4) {
                    Text(w.title).font(.system(size: 12, weight: .medium)).lineLimit(1)
                    Text(w.why).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            if failed > 0 { note(tr("\(failed) could not be reached", "\(failed) fikk ikke beskjeden"), .orange) }
            if skipped > 0 {
                note(tr("Skipped \(skipped) whose provider has no quota left", "Hoppet over \(skipped) som er tom for kvote"), .secondary)
            }
        }
    }
    func note(_ t: String, _ c: Color) -> some View {
        Text(t).font(.system(size: 11)).foregroundStyle(c).fixedSize(horizontal: false, vertical: true).padding(.leading, 28).padding(.vertical, 2)
    }
}
