import SwiftUI

struct FallbackView: View {
    @ObservedObject var vpn: VPNManager

    var body: some View {
        GeometryReader { geo in
            let maxW = min(geo.size.width, 520)
            ScrollView(showsIndicators: false) {
                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    VStack(alignment: .leading, spacing: 18) {
                        headerRow
                        prioritySection
                        availableSection
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 14)
                    .padding(.bottom, 24)
                    .frame(width: maxW, alignment: .leading)
                    Spacer(minLength: 0)
                }
            }
        }
    }

    private var headerRow: some View {
        HStack(spacing: 10) {
            MarkIconView(kind: "route", color: LanunColors.cyanText, size: 22)
            Text("Auto Switch")
                .font(.system(size: 20, weight: .bold))
                .foregroundColor(LanunColors.textPrimary)
            Spacer(minLength: 8)
            Toggle(
                "Auto Switch",
                isOn: Binding(
                    get: { vpn.autoSwitchEnabled },
                    set: { vpn.setAutoSwitchEnabled($0) }
                )
            )
            .labelsHidden()
            .tint(LanunColors.cyan)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Auto Switch")
    }

    private var prioritySection: some View {
        let priority = vpn.fallbackPriorityProfiles
        let tried = Set(vpn.fallbackTriedIds)

        return VStack(alignment: .leading, spacing: 10) {
            Text("PRIORITY · \(priority.count)")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(LanunColors.cyanText)

            if priority.isEmpty {
                Text("Choose a backup below.")
                    .font(.system(size: 14))
                    .foregroundColor(LanunColors.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                    .lanunGlass(radius: 14)
            } else {
                VStack(spacing: 10) {
                    ForEach(Array(priority.enumerated()), id: \.element.id) { idx, profile in
                        let isCurrent = profile.id == vpn.selectedProfileId
                        let isTried = !isCurrent && tried.contains(profile.id)

                        HStack(spacing: 12) {
                            Text(String(format: "%02d", idx + 1))
                                .font(.system(size: 14, weight: .bold, design: .monospaced))
                                .foregroundColor(isCurrent ? LanunColors.cyanText : LanunColors.textSecondary)
                                .frame(width: 24, alignment: .leading)

                            VStack(alignment: .leading, spacing: 3) {
                                Text(profile.name)
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundColor(LanunColors.textPrimary)
                                    .lineLimit(1)

                                let stateSuffix = isCurrent ? " · Current" : (isTried ? " · Tried" : "")
                                Text("\(profile.fallbackSummaryLabel)\(stateSuffix)")
                                    .font(.system(size: 12))
                                    .foregroundColor(isCurrent ? LanunColors.cyanText : LanunColors.textSecondary)
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)

                            HStack(spacing: 2) {
                                Button {
                                    vpn.moveFallbackProfile(profile.id, delta: -1)
                                } label: {
                                    MarkIconView(
                                        kind: "up",
                                        color: idx == 0 ? LanunColors.textSecondary.opacity(0.35) : LanunColors.textPrimary,
                                        size: 16
                                    )
                                    .frame(width: 44, height: 44)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .disabled(idx == 0)
                                .accessibilityLabel("Move \(profile.name) up")

                                Button {
                                    vpn.moveFallbackProfile(profile.id, delta: 1)
                                } label: {
                                    MarkIconView(
                                        kind: "down",
                                        color: idx + 1 == priority.count ? LanunColors.textSecondary.opacity(0.35) : LanunColors.textPrimary,
                                        size: 16
                                    )
                                    .frame(width: 44, height: 44)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .disabled(idx + 1 == priority.count)
                                .accessibilityLabel("Move \(profile.name) down")

                                Button {
                                    vpn.removeFallbackProfile(profile.id)
                                } label: {
                                    MarkIconView(
                                        kind: "minus",
                                        color: Color(red: 1.0, green: 0.48, blue: 0.52),
                                        size: 16
                                    )
                                    .frame(width: 44, height: 44)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Remove \(profile.name) from priority")
                            }
                        }
                        .padding(.leading, 14)
                        .padding(.trailing, 6)
                        .padding(.vertical, 8)
                        .lanunGlass(highlighted: isCurrent, radius: 14)
                    }
                }
            }
        }
    }

    private var availableSection: some View {
        let available = vpn.availableFallbackProfiles

        return VStack(alignment: .leading, spacing: 10) {
            Text("AVAILABLE")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(LanunColors.textSecondary)

            if available.isEmpty {
                Text("Add a non-SSH profile in Nodes.")
                    .font(.system(size: 14))
                    .foregroundColor(LanunColors.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                    .lanunGlass(radius: 14)
            } else {
                VStack(spacing: 10) {
                    ForEach(available) { profile in
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(profile.name)
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundColor(LanunColors.textPrimary)
                                    .lineLimit(1)
                                Text(profile.fallbackSummaryLabel)
                                    .font(.system(size: 12))
                                    .foregroundColor(LanunColors.textSecondary)
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)

                            Button {
                                vpn.addFallbackProfile(profile.id)
                            } label: {
                                MarkIconView(kind: "plus", color: LanunColors.cyanText, size: 17)
                                    .frame(width: 44, height: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Add \(profile.name) to priority")
                        }
                        .padding(.leading, 14)
                        .padding(.trailing, 6)
                        .padding(.vertical, 8)
                        .lanunGlass(radius: 14)
                    }
                }
            }
        }
    }
}
