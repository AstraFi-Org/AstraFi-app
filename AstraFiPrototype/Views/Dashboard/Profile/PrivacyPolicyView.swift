import SwiftUI

struct PrivacyPolicyView: View {
    var body: some View {
        List {
            Section {
                Text("AstraFi is operated by Team Of AstraFi. This policy explains how information is handled when you use the AstraFi iOS app.")
                Text("Contact: astrafi2580@gmail.com")
            } header: {
                Text("Who we are")
            }

            Section("Information you provide") {
                Text("AstraFi processes account details such as your name and email address, plus financial information you choose to enter, including income, expenses, assets, investments, loans, insurance, and goals.")
                Text("If you upload a financial document or image, the app uses it to extract information for the feature you selected. Profile photos are stored with your account.")
            }

            Section("Connected accounts and market data") {
                Text("If you choose to connect Upstox, AstraFi uses Upstox authorization to retrieve supported profile and investment information, such as holdings, positions, mutual fund holdings, orders, and SIPs. You can disconnect the integration in the app. AstraFi does not connect to other trading platforms unless a connection option is shown and working in the app.")
                Text("AstraFi requests market and company information from providers such as Finnhub, Financial Modeling Prep, Yahoo Finance, Binance, and AMFI to display investment information. These requests may include the security or company you search for.")
            }

            Section("How information is used and shared") {
                Text("Information is used to provide account access, display your financial profile, calculate reports and projections, and support features you request. Account data is stored using Supabase services. If AI explanations are enabled in a release, the facts needed to generate an explanation may be sent to the configured AI provider. Do not include information you do not want processed by that provider.")
                Text("AstraFi does not intentionally sell personal information. Service providers process information to provide app functionality under their own terms and privacy practices.")
            }

            Section("Storage, security, and retention") {
                Text("AstraFi uses service and device protections intended to safeguard information. Upstox access tokens are stored in the device keychain. No method of transmission or storage can be guaranteed completely secure.")
                Text("Information is retained while your account is active or as needed to provide the service. You can initiate account deletion from Profile → Privacy Controls. Deletion removes your account and associated app records; copies held temporarily in provider backups may remain until those backups expire under the provider's retention schedule.")
            }

            Section("Your choices and contact") {
                Text("You can update saved financial information in the app, disconnect supported account connections, manage available device permissions in iOS Settings, or request help with your data by contacting us.")
                Link("Email Team Of AstraFi", destination: URL(string: "mailto:astrafi2580@gmail.com")!)
                Link("AstraFi website", destination: URL(string: "https://astrafi-seven.vercel.app/")!)
            }

            Section {
                Text("Last updated: December 3, 2026")
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Privacy Policy")
        .navigationBarTitleDisplayMode(.inline)
    }
}
