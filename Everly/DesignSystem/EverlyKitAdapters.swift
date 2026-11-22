import SwiftUI
import EverlyKit

// Feature modules depend on these aliases instead of importing a concrete
// control implementation. This keeps the migration boundary in one place.
typealias EverlyTextField = EverlyKit.EverlyTextField
typealias EverlyChatTextInput = EverlyKit.EverlyChatTextInput
typealias EverlyTextEditor = EverlyKit.EverlyTextEditor
typealias EverlyDropdown<Option: Hashable> = EverlyKit.EverlyDropdown<Option>
typealias EverlyToggle = EverlyKit.EverlyToggle
typealias EverlyStepper = EverlyKit.EverlyStepper
typealias EverlyProgressView = EverlyKit.EverlyProgressView
typealias EverlyCalendarPicker = EverlyKit.EverlyCalendarPicker
typealias EverlyActionMenu = EverlyKit.EverlyActionMenu
typealias EverlyTabBar<Item: Hashable> = EverlyKit.EverlyTabBar<Item>
typealias EverlySegmentedControl<Item: Hashable> = EverlyKit.EverlySegmentedControl<Item>
typealias EverlyDrawnButton<Label: View> = EverlyKit.EverlyButton<Label>
typealias EverlyButton<Label: View> = EverlyKit.EverlyButton<Label>
typealias EverlyPressable<Label: View> = EverlyKit.EverlyPressable<Label>
typealias EverlyCard<Content: View> = EverlyKit.EverlyCard<Content>
typealias EverlyDivider = EverlyKit.EverlyDivider
typealias EverlyProgressBar = EverlyKit.EverlyProgressBar
typealias EverlyDateField = EverlyKit.EverlyDateField
typealias EverlyKitPressStyle = EverlyKit.EverlyKitPressStyle
typealias EverlyKitMotion = EverlyKit.EverlyKitMotion
