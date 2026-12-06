import SwiftUI

struct AdvancedUsersView: View {
    let viewModel: IntercomViewModel
    @Binding var selectedTab: AppTab
    @State private var settings: DestinationSettingsTarget?
    @State private var pendingDelete: PendingDestinationDelete?

    var body: some View {
        List {
            Group {
                CurrentCallSection(viewModel: viewModel, selectedTab: $selectedTab)
                CallStorageSection(viewModel: viewModel)
                Section {
                    if viewModel.directoryUsers.isEmpty {
                        ContentUnavailableView("No Saved Users", systemImage: "person.2",
                            description: Text("Invite someone, or accept an invitation to save each other."))
                    }
                    ForEach(viewModel.directoryUsers) { user in
                        Button {
                            if user.isRegistered {
                                viewModel.open(.user(user.id)) { selectedTab = .call }
                            } else {
                                viewModel.showContactPerson(user.id)
                            }
                        } label: {
                            AdvancedRecordRow(
                                title: user.resolvedDisplayName,
                                value: userValue(user),
                                detail: user.isRegistered
                                    ? "Name shared by this person: \(user.displayName)"
                                    : "memberIDs [] · principal nil",
                                state: viewModel.isInCall(with: .user(user.id))
                                    ? viewModel.callStatus(for: viewModel.activeGroupID).title : nil
                            )
                        }
                        .directoryRowButtonStyle()
                        .accessibilityIdentifier("standardUser-\(user.id)")
                        .destinationRowActions(.user(user.id), name: user.resolvedDisplayName, viewModel: viewModel,
                                               settings: $settings, pending: $pendingDelete)
                    }
                } header: {
                    Text(verbatim: "Saved Users \(viewModel.directoryUsers.count)")
                } footer: {
                    Text("""
                        Saved names may have no identity yet. Direct invitations register a person. \
                        Removing a saved user also removes their direct group and ends a call with them. \
                        Regular groups keep them.
                        """)
                }
                AdvancedInvitationsSection(viewModel: viewModel)
                CallErrorSection(viewModel: viewModel)
            }
            .contentRows()
        }
        .readableScrollWidth()
        .navigationTitle("Users")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Add Person", systemImage: "plus") { viewModel.beginContactInvitationPresentation() }
                    .disabled(!viewModel.canEditSavedGroups)
                    .accessibilityIdentifier("inviteContactButton")
            }
        }
        .screenBackground(AppColorPalette.listScreenBackground)
        .accessibilityIdentifier("standardUsersList")
        .destinationSettingsSheet($settings, viewModel: viewModel)
        .destinationDeleteConfirmation($pendingDelete, viewModel: viewModel)
    }

    /// `SavedUser` as stored: the direct group's short id and the device count, or no direct group yet.
    private func userValue(_ user: SavedUser) -> String {
        let devices = user.deviceKeys?.count ?? user.memberIDs.count
        guard let direct = viewModel.existingDirectCall(for: user.id) else { return "No direct group yet" }
        return "Direct \(direct.id.shortRecordID) · \(devices) \(devices == 1 ? "device" : "devices")"
    }
}

struct AdvancedGroupsView: View {
    let viewModel: IntercomViewModel
    @Binding var selectedTab: AppTab
    @State private var createsGroup = false
    @State private var previousSelection: UUID?
    @State private var settings: DestinationSettingsTarget?
    @State private var pendingDelete: PendingDestinationDelete?

    var body: some View {
        List {
            Group {
                CurrentCallSection(viewModel: viewModel, selectedTab: $selectedTab)
                CallStorageSection(viewModel: viewModel)
                Section {
                    if viewModel.regularGroups.isEmpty {
                        ContentUnavailableView(
                            "No Groups Yet", systemImage: "person.3",
                            description: Text("Create a group or open an invitation from a friend."))
                    }
                    ForEach(viewModel.regularGroups) { group in
                        Button {
                            viewModel.open(.group(group.id)) { selectedTab = .call }
                        } label: {
                            AdvancedRecordRow(title: group.name, value: groupValue(group),
                                              detail: group.id.shortRecordID, monospacedDetail: true,
                                              state: viewModel.isInCall(with: .group(group.id)) ? "active" : nil)
                        }
                        .directoryRowButtonStyle()
                        .accessibilityIdentifier("standardGroup-\(group.id)")
                        .destinationRowActions(.group(group.id), name: group.name, viewModel: viewModel,
                                               settings: $settings, pending: $pendingDelete)
                    }
                } header: {
                    Text(verbatim: "Saved Groups \(viewModel.regularGroups.count)")
                }
                let directGroups = viewModel.groups.filter { $0.kind == .direct }
                if !directGroups.isEmpty {
                    // The internal groups behind one-to-one calls; members are fixed, so no row actions.
                    Section {
                        ForEach(directGroups) { group in
                            let state = viewModel.isInCall(with: .group(group.id)) ? "active" : nil
                            let row = AdvancedRecordRow(title: viewModel.callTitle(for: group),
                                                        value: "Direct · \(group.members.count.memberCountText)",
                                                        detail: group.id.shortRecordID, monospacedDetail: true,
                                                        state: state)
                            if let userID = viewModel.savedUserID(forDirectCall: group) {
                                Button {
                                    viewModel.open(.user(userID)) { selectedTab = .call }
                                } label: { row }
                                .directoryRowButtonStyle()
                                .accessibilityIdentifier("advancedDirectGroup-\(group.id)")
                            } else {
                                row.accessibilityIdentifier("advancedDirectGroup-\(group.id)")
                            }
                        }
                    } header: {
                        Text(verbatim: "Direct Groups \(directGroups.count)")
                    }
                }
                CallErrorSection(viewModel: viewModel)
            }
            .contentRows()
        }
        .readableScrollWidth()
        .navigationTitle("Groups")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("New Group", systemImage: "plus") {
                    previousSelection = viewModel.selectedGroup?.id; createsGroup = true
                }
                    .disabled(!viewModel.canManageRegularGroups).accessibilityIdentifier("standardCreateGroupButton")
            }
        }
        .screenBackground(AppColorPalette.listScreenBackground)
        .sheet(
            isPresented: $createsGroup,
            onDismiss: {
                if viewModel.selectedGroup?.id != previousSelection { selectedTab = .call }
            },
            content: { SavedUsersView(viewModel: viewModel) }
        )
        .destinationSettingsSheet($settings, viewModel: viewModel)
        .destinationDeleteConfirmation($pendingDelete, viewModel: viewModel)
        .onAppear { if selectedTab == .groups { viewModel.acknowledgeVisibleGroupTabInvitations() } }
        .onChange(of: selectedTab) { _, tab in if tab == .groups { viewModel.acknowledgeVisibleGroupTabInvitations() } }
        .onChange(of: viewModel.contactInvitationRevision) { _, _ in
            if selectedTab == .groups { viewModel.acknowledgeVisibleGroupTabInvitations() }
        }
        .accessibilityIdentifier("standardGroupsList")
    }

    /// Member count and whether the stored call key is present (`groupsMissingKeys`).
    private func groupValue(_ group: IntercomGroup) -> String {
        let keyStatus = viewModel.groupsMissingKeys.contains(group.id) ? "key missing" : "key ready"
        return "\(group.members.count.memberCountText) · \(keyStatus)"
    }
}

/// One implementation record: the name, its stored values, an identifier line and the live state.
/// Advanced rows never reuse Standard's list parts or wording.
struct AdvancedRecordRow: View {
    let title: String
    let value: String
    let detail: String
    var monospacedDetail = false
    var state: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: title).font(.headline).foregroundStyle(Color.primary)
                Text(verbatim: value).font(.subheadline).foregroundStyle(Color.primary)
                Text(verbatim: detail)
                    .font(monospacedDetail ? .caption.monospaced() : .caption)
                    .foregroundStyle(Color.secondary)
            }
            Spacer(minLength: AppSpacing.small)
            if let state {
                Label {
                    Text(verbatim: state)
                } icon: {
                    Image(systemName: "circle.fill").font(.system(size: 7)).foregroundStyle(AppColorPalette.success)
                }
                .font(.caption)
                .foregroundStyle(Color.secondary)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

private extension Int {
    var memberCountText: String { "\(self) \(self == 1 ? "member" : "members")" }
}

private extension UUID {
    /// The first eight hex digits, as the design shows record ids.
    var shortRecordID: String { String(uuidString.prefix(8)).lowercased() }
}
