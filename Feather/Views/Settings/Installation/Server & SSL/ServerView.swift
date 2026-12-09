//
//  ServerView.swift
//  Feather
//  Created by samara on 6.05.2025.
//

import SwiftUI
import NimbleViews

struct ServerView: View {
    @AppStorage("Feather.ipFix") private var _ipFix: Bool = false
    @AppStorage("Feather.serverMethod") private var _serverMethod: Int = 0
    @AppStorage("Feather.fullyLocalTLS.autoRefresh") private var _automaticRefresh = true
    @StateObject private var _tls = FullyLocalTLSManager.shared
    @State private var _password = ""
    @State private var _showAdvanced = false

    private let _serverMethods: [String] = [
        .localized("Fully Local"), .localized("Semi Local")
    ]

    var body: some View {
        Group {
            Section {
                Picker(.localized("Server Type"), systemImage: "server.rack", selection: $_serverMethod) {
                    ForEach(_serverMethods.indices, id: \.description) { index in
                        Text(_serverMethods[index]).tag(index)
                    }
                }
                Toggle(.localized("Only use localhost address"),
                       systemImage: "lifepreserver", isOn: $_ipFix)
                    .disabled(_serverMethod != 1)
            }

            if _serverMethod == 0 {
                Section {
                    Label(_tls.authenticated ? .localized("Authenticated") : .localized("Not Authenticated"),
                          systemImage: _tls.authenticated ? "checkmark.shield" : "exclamationmark.shield")
                        .foregroundStyle(_tls.authenticated ? Color.green : Color.red)

                    if !_tls.authenticated || !_tls.hasSavedPassword {
                        SecureField(.localized("Enter Password"), text: $_password)
                            .textContentType(.password)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .disabled(_tls.busy)
                        Button(_tls.authenticated ? "Habilitar atualização com senha" : .localized("Authenticate")) {
                            let password = _password
                            _password = ""
                            _tls.authenticate(password: password)
                        }
                        .disabled(_password.isEmpty || _tls.busy)
                    }

                    if _tls.authenticated {
                        Button(.localized("Deauthenticate"), role: .destructive) {
                            _password = ""
                            _tls.deauthenticate()
                        }
                        .disabled(_tls.busy)
                    }
                } footer: {
                    if _tls.authenticated && !_tls.hasSavedPassword {
                        Text("O certificado já instalado foi preservado. Informe a senha uma única vez para permitir atualizações futuras pelo Keychain.")
                    }
                }

                Section {
                    if let info = _tls.info {
                        let expired = !info.isCurrent
                        let near = info.daysRemaining <= 7
                        Label(expired ? "Fora da validade" : "Certificado válido",
                              systemImage: expired || near ? "exclamationmark.shield" : "checkmark.shield.fill")
                            .foregroundStyle(expired ? Color.red : (near ? Color.orange : Color.green))
                        LabeledContent("Validade restante", value: "\(info.daysRemaining) dias")
                        ProgressView(value: min(1, max(0, info.notAfter.timeIntervalSinceNow /
                            max(1, info.notAfter.timeIntervalSince(info.notBefore)))))
                            .tint(expired ? .red : (near ? .orange : .green))
                        LabeledContent("Domínio", value: info.subject)
                        LabeledContent("Emissor", value: info.issuer)
                        LabeledContent("Válido desde") { Text(info.notBefore.formatted(date: .numeric, time: .shortened)) }
                        LabeledContent("Expira em") { Text(info.notAfter.formatted(date: .numeric, time: .shortened)) }
                        LabeledContent("Chave pública", value: info.keyDescription)
                        if let date = _tls.installedAt {
                            LabeledContent("Última instalação local") { Text(date.formatted(date: .numeric, time: .shortened)) }
                        }
                        DisclosureGroup("Informações avançadas", isExpanded: $_showAdvanced) {
                            LabeledContent("Versão", value: "X.509 v\(info.version)")
                            LabeledContent("Assinatura", value: info.signature)
                            VStack(alignment: .leading, spacing: 5) {
                                Text("Número de série").font(.caption).foregroundStyle(.secondary)
                                Text(info.serial).font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
                            }
                            VStack(alignment: .leading, spacing: 5) {
                                Text("Impressão digital SHA-256").font(.caption).foregroundStyle(.secondary)
                                Text(info.fingerprint).font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
                            }
                            VStack(alignment: .leading, spacing: 5) {
                                Text("Domínios autorizados (SAN)").font(.caption).foregroundStyle(.secondary)
                                Text(info.domains.isEmpty ? "Indisponível" : info.domains.joined(separator: "\n"))
                                    .font(.footnote).textSelection(.enabled)
                            }
                        }
                    } else {
                        Text(_tls.authenticated ? "Não foi possível ler o certificado local." : "Nenhum certificado SSL instalado.")
                            .foregroundStyle(.secondary)
                    }
                    LabeledContent("Origem dos dados", value: "Certificado local")
                } header: {
                    Text("Certificado SSL")
                } footer: {
                    Text("Os dados e as datas são lidos do certificado armazenado no dispositivo. A indicação de validade se refere ao período X.509; não é uma consulta de revogação.")
                }

                Section {
                    Toggle("Atualização automática", isOn: $_automaticRefresh)
                    if _tls.authenticated && _tls.hasSavedPassword {
                        Button {
                            _tls.updateManually()
                        } label: {
                            Label("Atualizar certificado", systemImage: "arrow.clockwise")
                        }
                        .disabled(_tls.busy)
                    }
                    if _tls.busy {
                        HStack { ProgressView(); Text("Verificando atualização…").foregroundStyle(.secondary) }
                    }
                    if let status = _tls.status {
                        Text(status).font(.footnote).foregroundStyle(.secondary)
                    }
                } header: {
                    Text("Renovação")
                } footer: {
                    Text("Com a senha salva, o Feather verifica em segundo plano ao abrir o app, uma vez a cada 24 horas, somente nos últimos 30 dias de validade. Nenhuma consulta é adicionada à instalação Fully Local.")
                }
            }
        }
        .onAppear { _tls.reload() }
        .onChange(of: _automaticRefresh) { enabled in
            if enabled { _tls.refreshIfNeeded() }
        }
        .onChange(of: _serverMethod) { method in
            if method == 0 { _tls.refreshIfNeeded() }
        }
    }
}
