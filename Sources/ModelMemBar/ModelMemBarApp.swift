import ModelMemBarCore
import SwiftUI

@main
struct ModelMemBarApp: App {
    @State private var viewModel = MonitorViewModel()

    var body: some Scene {
        MenuBarExtra {
            PopoverContentView(viewModel: viewModel)
                .onAppear {
                    viewModel.isPopoverOpen = true
                }
                .onDisappear {
                    viewModel.isPopoverOpen = false
                }
        } label: {
            MenuBarLabelView(
                text: viewModel.menuBarText,
                pressure: viewModel.pressureLevel
            )
        }
        .menuBarExtraStyle(.window)
    }
}

private struct MenuBarLabelView: View {
    let text: String
    let pressure: MemoryPressureLevel

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "circle.fill")
                .font(.system(size: 7))
                .foregroundStyle(pressureColor)
            Text(text)
                .font(.system(size: 12, weight: .medium, design: .monospaced))
                .monospacedDigit()
        }
    }

    private var pressureColor: Color {
        switch pressure {
        case .normal: return .green
        case .warning: return .orange
        case .critical: return .red
        }
    }
}
