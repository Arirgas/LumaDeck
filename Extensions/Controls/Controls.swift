import SwiftUI
import WidgetKit
import AppIntents

@main
struct LumaControls: WidgetBundle {
    var body: some Widget {
        OverviewControl()
        LightControl()
        ModeControl()
        ProfileControl()
        RemoteControl()
        SoundControl()
    }
}

private protocol SectionControl: ControlWidget {
    var destination: LumaDestination { get }
    var title: LocalizedStringResource { get }
    var icon: String { get }
}

private extension SectionControl {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "org.lumadeck.macos.controls." + destination.rawValue) {
            ControlWidgetButton(action: OpenLumaSection(destination)) {
                Label {
                    Text(title)
                } icon: {
                    Image(systemName: icon)
                }
            }
        }
        .displayName(title)
        .description("Open a section of LumaDeck.")
    }
}

private struct OverviewControl: SectionControl {
    let destination = LumaDestination.overview
    let title: LocalizedStringResource = "Displays"
    let icon = "display"
}

private struct LightControl: SectionControl {
    let destination = LumaDestination.light
    let title: LocalizedStringResource = "Brightness & Color"
    let icon = "sun.max.fill"
}

private struct ModeControl: SectionControl {
    let destination = LumaDestination.modes
    let title: LocalizedStringResource = "Resolution"
    let icon = "rectangle.expand.vertical"
}

private struct ProfileControl: SectionControl {
    let destination = LumaDestination.profiles
    let title: LocalizedStringResource = "Profiles"
    let icon = "square.stack.3d.up"
}

private struct RemoteControl: SectionControl {
    let destination = LumaDestination.remote
    let title: LocalizedStringResource = "TV Remote"
    let icon = "tv"
}

private struct SoundControl: SectionControl {
    let destination = LumaDestination.sound
    let title: LocalizedStringResource = "Audio"
    let icon = "speaker.wave.2.fill"
}
