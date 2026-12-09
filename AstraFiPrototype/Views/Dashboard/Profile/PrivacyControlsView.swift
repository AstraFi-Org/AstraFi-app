import SwiftUI
import Supabase
import Auth
import UserNotifications

@Observable
class PrivacyPermissionManager {
    var notificationsStatus: UNAuthorizationStatus = .notDetermined
    
    init() {
        refreshAll()
    }
    
    func refreshAll() {
        UNUserNotificationCenter.current().getNotificationSettings { [weak self] settings in
            DispatchQueue.main.async {
                self?.notificationsStatus = settings.authorizationStatus
            }
        }
        
    }
    
    // Request functions
    func requestNotifications(completion: @escaping (Bool) -> Void) {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge, .sound]) { [weak self] granted, _ in
            DispatchQueue.main.async {
                self?.refreshAll()
                completion(granted)
            }
        }
    }
    
}

struct PrivacyControlsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppStateManager.self) var appState
    @Environment(\.scenePhase) private var scenePhase
    
    @State private var permissionManager = PrivacyPermissionManager()
    
    // Alerts state
    @State private var alertMessage: String?
    @State private var showingAlert = false
    @State private var showingSettingsRedirectAlert = false
    @State private var redirectedPermissionName = ""
    
    // Account deletion state
    @State private var showingDeleteConfirmation = false
    @State private var showingDeleteFinalSuccess = false
    @State private var isDeleting = false
    
    var body: some View {
        List {
            Section {
                privacyHeader
            }
            .listRowBackground(Color.clear)
            
            Section {
                makePermissionToggleRow(
                    title: "Push Notifications",
                    subtitle: "Receive alerts for plan updates and insurance renewal reminders.",
                    icon: "bell.badge.fill",
                    color: Color(hex: "#FF3B30"),
                    status: notificationStatusString,
                    isOn: isNotificationAuthorized,
                    onToggleChanged: { _ in handleToggleTap("Notifications") }
                )
            } header: {
                Text("Notifications")
            } footer: {
                Text("Notifications can be enabled or changed in iPhone Settings.")
            }
            
            Section {
                Button(role: .destructive) {
                    showingDeleteConfirmation = true
                } label: {
                    HStack {
                        Spacer()
                        if isDeleting {
                            ProgressView("Deleting account…")
                        } else {
                            Image(systemName: "trash")
                                .font(.system(size: 16, weight: .semibold))
                            Text("Delete Account")
                                .fontWeight(.semibold)
                        }
                        Spacer()
                    }
                    .padding(.vertical, 5)
                }
                .disabled(isDeleting)
            } header: {
                Text("Account Deletion")
            } footer: {
                Text("Deleting your account will permanently delete all financial data, profile, and settings from our secure servers.")
            }
        }
        .navigationTitle("Privacy Controls")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                Button { dismiss() } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundColor(.primary)
                }
            }
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                permissionManager.refreshAll()
            }
        }
        .onAppear {
            permissionManager.refreshAll()
        }
        // Redirect Alert
        .alert(isPresented: $showingSettingsRedirectAlert) {
            Alert(
                title: Text("Modify \(redirectedPermissionName) Permission"),
                message: Text("To change this permission, please open system Settings and toggle \(redirectedPermissionName)."),
                primaryButton: .default(Text("Open Settings")) {
                    openSystemSettings()
                },
                secondaryButton: .cancel()
            )
        }
        // General Alert
        .alert(isPresented: $showingAlert) {
            Alert(
                title: Text("Privacy Consent"),
                message: Text(alertMessage ?? ""),
                dismissButton: .default(Text("OK"))
            )
        }
        // Account Deletion Alert Flow
        .alert("Permanently Delete Account?", isPresented: $showingDeleteConfirmation) {
            Button("Cancel", role: .cancel) { }
            Button("Delete Account", role: .destructive) {
                performAccountDeletion()
            }
        } message: {
            Text("This action is permanent. All your data, active synced credentials, and financial plans will be deleted instantly. You cannot undo this.")
        }
        .sheet(isPresented: $showingDeleteFinalSuccess) {
            VStack(spacing: 24) {
                Spacer()
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 80))
                    .foregroundColor(.green)
                
                VStack(spacing: 8) {
                    Text("Account Deleted")
                        .font(.title2)
                        .fontWeight(.bold)
                    Text("All your data has been permanently deleted from AstraFi servers.")
                        .font(.body)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                }
                
                Spacer()
                
                Button(action: {
                    showingDeleteFinalSuccess = false
                    Task {
                        await appState.signOut()
                    }
                }) {
                    Text("Done")
                        .fontWeight(.semibold)
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding()
                        .background(Color.blue)
                        .cornerRadius(12)
                        .padding(.horizontal, 24)
                }
                .padding(.bottom, 24)
            }
            .interactiveDismissDisabled()
        }
    }
    
    // Header View
    private var privacyHeader: some View {
        VStack(spacing: 12) {
            Image(systemName: "hand.raised.fill")
                .font(.system(size: 60))
                .foregroundStyle(.blue.gradient)
                .shadow(color: .blue.opacity(0.2), radius: 10, y: 5)
            
            Text("AstraFi Privacy Center")
                .font(.title3)
                .fontWeight(.bold)
            
            Text("Review your privacy information and manage account deletion.")
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 8)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
    }
    
    // Permission Status Checkers
    private var notificationStatusString: String {
        switch permissionManager.notificationsStatus {
        case .authorized, .provisional, .ephemeral: return "Allowed"
        case .denied: return "Denied"
        case .notDetermined: return "Not Requested"
        default: return "Not Requested"
        }
    }
    
    private var isNotificationAuthorized: Bool {
        permissionManager.notificationsStatus == .authorized || permissionManager.notificationsStatus == .provisional
    }
    
    // Toggles logic
    private func handleToggleTap(_ type: String) {
        switch type {
        case "Notifications":
            if permissionManager.notificationsStatus == .notDetermined {
                permissionManager.requestNotifications { _ in }
            } else {
                redirectedPermissionName = "Notifications"
                showingSettingsRedirectAlert = true
            }
        default:
            break
        }
    }
    
    private func openSystemSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString), UIApplication.shared.canOpenURL(url) else {
            return
        }
        UIApplication.shared.open(url)
    }
    
    private func performAccountDeletion() {
        isDeleting = true
        Task {
            defer { isDeleting = false }
            do {
                let session = try await supabase.auth.session
                guard let url = URL(string: "https://vldnxejhmiovdhjxxgdz.supabase.co/functions/v1/delete-account") else {
                    throw URLError(.badURL)
                }
                var request = URLRequest(url: url)
                request.httpMethod = "POST"
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.setValue("Bearer \(session.accessToken)", forHTTPHeaderField: "Authorization")
                request.setValue("sb_publishable_PXbdp55T-1W50F6_18twdg_laCNJKqR", forHTTPHeaderField: "apikey")
                request.httpBody = Data("{}".utf8)

                let (_, response) = try await URLSession.shared.data(for: request)
                guard let response = response as? HTTPURLResponse,
                      (200..<300).contains(response.statusCode) else {
                    throw NSError(domain: "AccountDeletion", code: 1, userInfo: [NSLocalizedDescriptionKey: "Account deletion could not be completed. Please try again or contact support."])
                }
                UpstoxViewModel.shared.disconnect()
                UserDefaults.standard.removeObject(forKey: "profileImageData")
                UserDefaults.standard.removeObject(forKey: "profileImageOwnerUserID")
                UserDefaults.standard.removeObject(forKey: "profileImagePendingUploadUserID")
                showingDeleteFinalSuccess = true
            } catch {
                alertMessage = error.localizedDescription
                showingAlert = true
            }
        }
    }
    
    // Helper builder for permission rows
    private func makePermissionToggleRow(
        title: String,
        subtitle: String,
        icon: String,
        color: Color,
        status: String,
        isOn: Bool,
        onToggleChanged: @escaping (Bool) -> Void
    ) -> some View {
        HStack(spacing: 12) {
            NativeSettingsIcon(systemName: icon, color: color)
            
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body)
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            
            Spacer(minLength: 8)
            
            // Text indicator of status (Allowed / Denied / Not Requested)
            Text(status)
                .font(.subheadline)
                .foregroundColor(.secondary)
            
            // Interactive toggle
            Toggle("", isOn: Binding(
                get: { isOn },
                set: { value in onToggleChanged(value) }
            ))
            .labelsHidden()
            .tint(Color(hex: "#34C759"))
        }
        .padding(.vertical, 5)
    }
}

// Replicating helper Views locally for self-containment and compile safety
private struct NativeSettingsToggleRow: View {
    let title: String
    let subtitle: String
    let icon: String
    let color: Color
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            HStack(spacing: 12) {
                NativeSettingsIcon(systemName: icon, color: color)

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.body)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(subtitle)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .tint(Color(hex: "#34C759"))
        .padding(.vertical, 5)
    }
}

private struct NativeSettingsIcon: View {
    let systemName: String
    let color: Color

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 30, height: 30)
            .background(color, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
}

#Preview {
    NavigationStack {
        PrivacyControlsView()
            .environment(AppStateManager())
    }
}
