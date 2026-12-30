import SwiftUI

struct AuthView: View {
    @EnvironmentObject private var auth: AuthManager

    @State private var email = ""
    @State private var password = ""
    @State private var isSignUp = false

    private var canSubmit: Bool {
        !email.isEmpty && password.count >= 6 && !auth.isLoading
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                CardStackArtwork(symbol: "waveform", size: 104)
                    .padding(.top, 48)
                Text("Teach")
                    .font(.largeTitle.bold())
                    .padding(.top, 20)
                Text("Karteikarten lernen, indem du laut antwortest.")
                    .font(.subheadline)
                    .foregroundStyle(Color.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.top, 4)
                accountForm
                    .padding(.top, 32)
                guestArea
                    .padding(.top, 28)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 24)
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollDismissesKeyboard(.interactively)
        .background(Theme.background)
    }

    private var accountForm: some View {
        VStack(spacing: 12) {
            VStack(spacing: 0) {
                TextField("E-Mail", text: $email)
                    .textContentType(.emailAddress)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .frame(minHeight: 52)
                Divider()
                SecureField("Passwort", text: $password)
                    .textContentType(isSignUp ? .newPassword : .password)
                    .frame(minHeight: 52)
            }
            .padding(.horizontal, 18)
            .background(Theme.card, in: Theme.cardShape)

            if let error = auth.errorMessage {
                Label(error, systemImage: "exclamationmark.circle")
                    .font(.footnote)
                    .foregroundStyle(Theme.falsch.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 4)
            }

            Button {
                submit()
            } label: {
                if auth.isLoading {
                    ProgressView().tint(.white)
                } else {
                    Text(isSignUp ? "Registrieren" : "Anmelden")
                }
            }
            .buttonStyle(ActionButtonStyle())
            .disabled(!canSubmit)

            Button(isSignUp ? "Ich habe schon ein Konto" : "Neues Konto erstellen") {
                isSignUp.toggle()
                auth.errorMessage = nil
            }
            .buttonStyle(ActionButtonStyle(kind: .quiet))
        }
    }

    private var guestArea: some View {
        VStack(spacing: 10) {
            Button("Als Gast fortfahren") { auth.continueAsGuest() }
                .buttonStyle(ActionButtonStyle(kind: .secondary))
            Text("Als Gast liegen deine Karten nur auf diesem Gerät, ohne Konto und ohne Cloud-Backup.")
                .font(.footnote)
                .foregroundStyle(Color.secondary)
                .multilineTextAlignment(.center)
        }
    }

    private func submit() {
        Task {
            if isSignUp {
                await auth.signUp(email: email, password: password)
            } else {
                await auth.signIn(email: email, password: password)
            }
        }
    }
}
