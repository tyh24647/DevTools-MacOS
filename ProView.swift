import SwiftUI
import StoreKit

struct ProView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var purchases: PurchaseStore

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 14) {
                    Image(systemName: "sparkles")
                        .font(.largeTitle)
                        .foregroundStyle(.purple)
                    Text("Your console, upgraded.")
                        .font(.largeTitle.bold())
                    Text("DevTools Pro")
                        .font(.headline)
                        .foregroundStyle(.secondary)
                    Label("Vue component inspection", systemImage: "square.stack.3d.up")
                    Label("Resource timing & waterfall", systemImage: "chart.bar.xaxis")
                    Label("Extra console tools & customization", systemImage: "slider.horizontal.3")
                }
                .padding(.vertical, 10)
            }
            if model.isPro {
                Section {
                    Label("Pro is active", systemImage: "checkmark.seal.fill")
                        .foregroundStyle(.green)
                }
            } else {
                Section("Choose your plan") {
                    if purchases.products.isEmpty {
                        Text("Loading purchase options…")
                            .foregroundStyle(.secondary)
                        Button("Reload products") {
                            Task {
                                await purchases.load()
                            }
                        }
                    }
                    ForEach(purchases.products) { product in
                        Button {
                            Task {
                                await purchases.purchase(product)
                            }
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(product.id == PurchaseStore.monthlyID ? "Monthly" : product.id == PurchaseStore.annualID ? "Yearly" : "Lifetime")
                                        .font(.headline)
                                    Text(planDetails(product))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(product.displayPrice + (product.id == PurchaseStore.monthlyID ? "/mo" : product.id == PurchaseStore.annualID ? "/yr" : ""))
                                    .font(.headline)
                            }
                            .padding(.vertical, 8)
                        }
                        .disabled(purchases.isPurchasing)
                    }
                }
            }
            Section {
                Button("Restore Purchases") {
                    Task {
                        await purchases.restore()
                    }
                }
                .disabled(purchases.isPurchasing)
                Link("Manage subscriptions", destination: URL(string: "https://apps.apple.com/account/subscriptions")!)
                Link("Terms of Use", destination: URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/")!)
                NavigationLink("Privacy") {
                    PrivacyView()
                }
            } footer: {
                Text("Payment is charged to your Apple Account. Eligible subscribers may receive a 7-day free trial when shown. After the trial, the selected subscription renews at its displayed price unless canceled at least 24 hours before the trial ends. Monthly and yearly subscriptions automatically renew unless canceled at least 24 hours before the current period ends. Manage or cancel in your App Store account settings. Lifetime unlocks the same Pro features without renewal. Buying lifetime does not cancel an existing subscription; cancel it in Manage subscriptions.")
            }
            if let message = purchases.message {
                Section {
                    Text(message)
                        .font(.footnote)
                }
            }
        }
        .navigationTitle("DevTools Pro")
    }

    private func planDetails(_ product: Product) -> String {
        let period = product.id == PurchaseStore.monthlyID ? "month" : "year"
        if purchases.trialEligibleIDs.contains(product.id) {
            return "7 days free, then \(product.displayPrice)/\(period). Cancel anytime."
        }
        if product.id == PurchaseStore.monthlyID { return "Renews monthly. Cancel anytime." }
        if product.id == PurchaseStore.annualID { return "Renews yearly. Cancel anytime." }
        return "One purchase. No recurring charge."
    }
}
