import SwiftUI

/// Upstream's adult gate: three everyday questions any adult can answer. All three right unlocks adult addons;
/// a miss deals a fresh round. On a TV the questions are asked one at a time.
struct AddonAgeGateView: View {
    let onPass: () -> Void
    let onClose: () -> Void

    private enum Phase { case asking, failed, verified }

    @State private var round = AddonAgeGateQuestion.pickThree()
    @State private var picks: [Int] = []
    @State private var phase: Phase = .asking
    @FocusState private var focusedOption: Int?
    @Environment(\.theme) private var theme

    var body: some View {
        ZStack {
            theme.background
            switch phase {
            case .verified where Studio.on:
                StudioEmpty(symbol: "checkmark", title: "You're in", message: "Adult addons are now shown on this profile.")
            case .failed where Studio.on:
                StudioEmpty(symbol: "xmark", title: "That's not it", message: "A fresh round is coming up in a moment.")
            case .verified:
                VStack(spacing: 22) {
                    Image(systemName: "checkmark.seal.fill").font(.system(size: 110)).foregroundStyle(theme.accent)
                    Text("You're in").font(.harborTitle).foregroundStyle(theme.ink)
                    Text("Adult addons are now shown on this profile.").font(.harborBody).foregroundStyle(theme.inkMuted)
                }
            case .failed:
                VStack(spacing: 22) {
                    Image(systemName: "xmark.circle").font(.system(size: 96, weight: .light)).foregroundStyle(theme.danger)
                    Text("That's not it").font(.harborTitle).foregroundStyle(theme.ink)
                    Text("A fresh round is coming up in a moment.").font(.harborBody).foregroundStyle(theme.inkMuted)
                }
            case .asking:
                question
            }
        }
    }

    private var question: some View {
        let index = min(picks.count, round.count - 1)
        let current = round[index]
        return VStack(alignment: .leading, spacing: 30) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Quick age check").font(.harborTitle).foregroundStyle(theme.ink)
                Text("Answer three everyday questions any adult would know, and adult addons unlock.")
                    .font(.harborBody).foregroundStyle(theme.inkMuted)
            }
            AddonEyebrow(text: "Question \(index + 1) of \(round.count)")
            Text(current.prompt).font(.harborRowTitle).foregroundStyle(theme.ink).lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)
            Group {
                if Studio.on { StudioGroup { options(current) } } else { VStack(spacing: 12) { options(current) } }
            }
            .id(index)
            Button("Cancel", action: onClose).buttonStyle(HarborButtonStyle(.ghost))
        }
        .frame(maxWidth: 1100, alignment: .leading)
        .padding(80)
        .defaultFocus($focusedOption, 0)
        .focusSection()
    }

    private func options(_ current: AddonAgeGateQuestion) -> some View {
        ForEach(Array(current.options.enumerated()), id: \.offset) { offset, option in
            Button {
                answer(offset)
            } label: {
                ListRowLabel(title: option)
            }
            .buttonStyle(ListRowButtonStyle())
            .focused($focusedOption, equals: offset)
        }
    }

    private func answer(_ option: Int) {
        guard phase == .asking, picks.count < round.count else { return }
        picks.append(option)
        guard picks.count == round.count else {
            focusedOption = 0
            return
        }
        let allCorrect = zip(round, picks).allSatisfy { $0.correct == $1 }
        if allCorrect {
            phase = .verified
            onPass()
            Task {
                try? await Task.sleep(for: .milliseconds(1700))
                onClose()
            }
        } else {
            phase = .failed
            Task {
                try? await Task.sleep(for: .milliseconds(1400))
                round = AddonAgeGateQuestion.pickThree()
                picks = []
                phase = .asking
                focusedOption = 0
            }
        }
    }
}

struct AddonAgeGateQuestion {
    let prompt: String
    let options: [String]
    let correct: Int

    /// Three random questions. Answers are shuffled too: in the bank the right one nearly always sits second.
    static func pickThree() -> [AddonAgeGateQuestion] {
        bank.shuffled().prefix(3).map { question in
            let order = Array(question.options.indices).shuffled()
            return AddonAgeGateQuestion(prompt: question.prompt, options: order.map { question.options[$0] },
                                        correct: order.firstIndex(of: question.correct) ?? 0)
        }
    }

    private static func q(_ prompt: String, _ options: [String], _ correct: Int = 1) -> AddonAgeGateQuestion {
        AddonAgeGateQuestion(prompt: prompt, options: options, correct: correct)
    }

    /// The question bank shipped by Harbor's desktop app.
    static let bank: [AddonAgeGateQuestion] = [
        q("Giving \"two weeks' notice\" at a job means:",
          ["Booking two weeks of holiday", "Telling your boss you're quitting", "Starting a probation period", "Demanding a raise within 14 days"]),
        q("A landlord asks for a \"deposit\" before move-in. What's it for?",
          ["Pre-paying the last month's rent", "A property registration tax", "Cover for damage when you leave", "Fee to the listing agent"], 2),
        q("Your account goes \"overdrawn\". What happened?",
          ["You earned interest above the limit", "You spent past your balance", "You hit the savings ceiling", "Your bank locked the account"]),
        q("\"Compound\" interest is calculated on:",
          ["Only the original sum borrowed", "Sum borrowed plus earned interest", "A fixed amount every month", "Whatever's left at year-end"]),
        q("You make an insurance claim. Before the insurer pays out, you usually:",
          ["Get all your past payments refunded", "Pay a set amount yourself first", "Receive a loyalty bonus instead", "Have the policy cancelled automatically"]),
        q("Friend asks you to \"co-sign\" a loan. You agree to:",
          ["Split the borrowed amount equally", "Pay if the friend defaults", "Witness the contract only", "Receive interest from the friend"]),
        q("You buy something \"in installments\". That means you:",
          ["Pay a one-time fee to reserve it", "Pay the total in smaller amounts over time", "Get a discount for paying early", "Lease it and return it after a while"]),
        q("A bill is set up via \"direct debit\". The biller can:",
          ["Charge a one-time fee only", "Pull money on a schedule", "Reverse old transactions", "Convert your currency"]),
        q("A mortgage is essentially:",
          ["Insurance that covers the home", "A loan tied to the property", "An agreement between landlord and tenant", "A yearly property tax bill"]),
        q("You only ever pay the minimum on a credit card each month. Over time you:",
          ["Pay no interest as long as the minimum is met", "Owe more, because interest keeps building on the rest",
           "Clear the balance in equal monthly steps", "Lower the card's interest rate automatically"]),
        q("The economy has \"inflation\". What's happening?",
          ["GDP is shrinking", "Prices are rising overall", "Currency is gaining strength", "Unemployment is climbing"]),
        q("A document needs to be \"notarised\". You take it to someone who will:",
          ["Translate it into another language", "Verify and witness the signing", "File it with the government", "Legally enforce it"]),
        q("You're given \"power of attorney\" for a relative. You can:",
          ["Inherit their property automatically", "Make decisions on their behalf", "Practise law in court for them", "Override their existing will"]),
        q("A laid-off employee receives \"severance\". That's:",
          ["The standard year-end bonus", "A payout when employment ends", "A retirement-fund withdrawal", "The signing bonus from year one"]),
        q("A will names someone as \"executor\". Their job is to:",
          ["Inherit the largest share", "Settle the estate's affairs", "Witness the signing only", "Approve the will in court"]),
        q("Your payslip shows \"gross\" and \"net\" pay. Net is:",
          ["The hourly rate", "What lands in your bank", "Just the bonus portion", "The same as gross"]),
        q("You sign an \"NDA\" with a company. You're agreeing to:",
          ["Not quit without long notice", "Not share their confidential info", "Waive any overtime claim", "Relocate if they ask"]),
        q("Interest rate on a loan is shown as a percentage. It tells you:",
          ["How many months the loan lasts", "The cost of borrowing per year", "The bank's quarterly profit", "Total fees in fixed dollars"]),
        q("A charge on your bank app sits as \"pending\" for a day. The merchant is:",
          ["Reversing it back to you", "Holding the funds before settling", "Charging double next week", "Refusing the transaction"]),
        q("Your boss says \"submit your timesheet by Friday\". You're recording:",
          ["Receipts for expenses", "Hours you worked this week", "Your holiday plans", "A complaint to HR"]),
        q("A new job's salary is \"pro-rated\" because you start mid-year. You'll receive:",
          ["The full annual amount upfront", "A share matching your months worked", "Double pay to catch you up", "Nothing until next year begins"]),
        q("A subscription \"auto-renews\" at the end of the term. That means:",
          ["It pauses until you reactivate", "It charges you for another period", "The price drops by half", "It cancels and refunds"]),
        q("A job offer's compensation is described as \"competitive\". That tells you:",
          ["You'll compete with peers for it", "It's broadly in line with the market", "It changes every quarter", "It's commission-only"]),
        q("You file a tax return as a \"sole proprietor\" or self-employed. You owe tax on:",
          ["Only the cash you withdrew", "Your business profit", "The total revenue", "Whatever's in your bank account"]),
    ]
}
