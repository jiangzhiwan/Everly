import SwiftUI

struct AdultGateView: View {
    @Bindable var viewModel: AdultGateViewModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: EverlyMetrics.sectionSpacing) {
                EverlyBrandMark(size: 64)
                    .accessibilityHidden(true)
                Text("成年确认")
                    .font(.largeTitle.bold())
                    .foregroundStyle(EverlyTheme.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                Text("久伴仅面向已满 18 岁的用户。出生日期只用于本机判断，不会保存或上传。")
                    .foregroundStyle(EverlyTheme.textSecondary)
                VStack(alignment: .leading, spacing: 16) {
                    DatePicker(
                        "出生日期",
                        selection: $viewModel.birthDate,
                        in: Date.distantPast...viewModel.latestBirthDate,
                        displayedComponents: .date
                    )
                    .datePickerStyle(.wheel)
                    .accessibilityIdentifier("adultGate.birthDate")
                    .privacySensitive()
                    EverlyToggle(AppLocalization.string("我声明自己已满 18 岁"), isOn: $viewModel.declarationAccepted)
                        .accessibilityIdentifier("adultGate.declaration")
                }
                .padding(16)
                .everlySurface()
                if let issue = viewModel.issue {
                    Text(issue.localizedTitle)
                        .foregroundStyle(EverlyTheme.destructive)
                        .accessibilityIdentifier("adultGate.issue")
                }
                EverlyButton(role: .prominent, action: viewModel.confirm) {
                    Text("确认并继续").font(.body.weight(.semibold))
                }
                .accessibilityIdentifier("adultGate.continue")
            }
            .frame(maxWidth: 520)
            .padding(EverlyMetrics.pagePadding)
            .frame(maxWidth: .infinity)
        }
        .everlyPageBackground()
    }
}
