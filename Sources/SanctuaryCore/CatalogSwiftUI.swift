/// SwiftUI: declarative view construction (roadmap item 2).
///
/// SwiftUI is not assumed pure as a whole. Only the names below are modelled: building a view or applying a modifier
/// describes UI and runs no effect, so the entries are pure. Every other SwiftUI symbol stays `.unknown`. A closure
/// handed to a modifier or a view (`Button` action, `.onAppear`, `.task`, `.onChange`) is charged where it is
/// written, to the enclosing function, as for every closure; there is no separate actions summary yet.
extension Catalog {
    /// The SDK the lists were checked against: the iOS SDK of the Xcode that built the corpus.
    public static let swiftUISDK = "iPhoneOS 27.3 (build 24C60)"

    /// Views, shapes and value types of SwiftUI that a view body constructs. Constructing one is pure.
    static let swiftUIViews = [
        "Text", "Image", "Label", "Button", "Link", "Toggle", "TextField", "SecureField", "TextEditor",
        "Picker",
        "DatePicker", "Stepper", "Slider", "ProgressView", "Gauge", "Menu", "ShareLink", "EditButton",
        "VStack", "HStack", "ZStack", "LazyVStack", "LazyHStack", "LazyVGrid", "LazyHGrid", "Grid", "GridRow",
        "Group", "GroupBox", "ControlGroup", "ViewThatFits", "AnyLayout", "AnyView", "EmptyView", "Spacer",
        "Divider", "ForEach", "List", "Form", "Section", "ScrollView", "ScrollViewReader", "GeometryReader",
        "DisclosureGroup", "LabeledContent", "ContentUnavailableView", "NavigationStack", "NavigationLink",
        "NavigationView", "NavigationSplitView", "TabView", "Tab", "ToolbarItem", "ToolbarItemGroup",
        "Rectangle", "RoundedRectangle", "Circle", "Capsule", "Ellipse", "Path", "Color", "Binding",
        "GridItem",
        "EdgeInsets", "StrokeStyle", "LocalizedStringKey", "DragGesture", "TapGesture", "LongPressGesture",
        "Animation", "Angle", "UnitPoint", "Alignment", "Font",
    ]

    /// Modifiers (and static members such as `.easeInOut`) that describe appearance, layout, behaviour wiring or
    /// accessibility. Applying one is pure; the closures they take are charged where written.
    static let swiftUIModifiers = [
        "font", "foregroundStyle", "foregroundColor", "disabled", "buttonStyle", "navigationTitle", "toolbar",
        "navigationBarTitleDisplayMode", "tag", "padding", "accessibilityLabel", "lineLimit", "onChange",
        "task",
        "frame", "opacity", "keyboardType", "autocorrectionDisabled", "textInputAutocapitalization",
        "contentShape", "background", "fill", "monospacedDigit", "accessibilityElement",
        "accessibilityHidden",
        "refreshable", "textContentType", "accessibilityAddTraits", "confirmationDialog", "fontWeight",
        "listStyle", "clipShape", "multilineTextAlignment", "listRowInsets", "alert", "listRowBackground",
        "pickerStyle", "overlay", "labelStyle", "monospaced", "textCase", "textFieldStyle", "textSelection",
        "accessibilityIdentifier", "contentMargins", "environment", "safeAreaInset", "bold", "italic",
        "underline", "controlSize", "id", "ignoresSafeArea", "searchable", "sensoryFeedback", "stroke",
        "onAppear", "onDisappear", "clipped", "presentationDetents", "resizable", "scaledToFill",
        "scaledToFit",
        "strokeBorder", "submitLabel", "swipeActions", "navigationDestination", "minimumScaleFactor",
        "animation", "aspectRatio", "contextMenu", "fixedSize", "offset", "onKeyPress", "onSubmit",
        "onTapGesture", "onLongPressGesture", "labelsHidden", "fullScreenCover", "sheet", "popover",
        "gesture",
        "rotationEffect", "scaleEffect", "strikethrough", "transition", "trim", "tint", "cornerRadius",
        "shadow",
        "blur", "border", "mask", "zIndex", "layoutPriority", "lineSpacing", "truncationMode",
        "allowsHitTesting",
        "listRowSeparator", "scrollContentBackground", "scrollDismissesKeyboard", "toolbarBackground",
        "symbolRenderingMode", "imageScale", "badge", "headerProminence", "tabItem",
        "navigationBarBackButtonHidden", "interactiveDismissDisabled", "focused", "redacted", "hidden",
        "preferredColorScheme", "onOpenURL", "accessibilityValue", "accessibilityHint", "dropDestination",
        "draggable", "matchedGeometryEffect", "scrollTargetBehavior", "containerRelativeFrame",
        "compositingGroup", "kerning", "tracking", "buttonBorderShape", "menuStyle", "toggleStyle",
        "listRowSpacing", "weight", "scrollIndicators", "navigationBarTitle", "easeInOut", "degrees",
        "adaptive",
    ]

    /// Types a modifier or a static member is declared on in the index (`SwiftUI.View.font`, `SwiftUI.Text.bold`,
    /// `SwiftUI.Shape.fill`, `SwiftUI.Animation.easeInOut`). Each modifier is listed per owner, never as `Owner.*`,
    /// so a modifier that is not in the list is an unknown callee.
    private static let swiftUIModifierOwners = [
        "View", "Text", "Image", "Shape", "InsettableShape", "Gesture", "Path", "Color", "Font", "Animation",
        "ShapeStyle", "ToolbarContent", "Scene", "Angle", "GridItem.Size", "Rectangle", "RoundedRectangle",
        "Circle", "Capsule", "Ellipse",
    ]

    /// Static members the corpus uses (`Font.title`, `Color.red`, `.bordered`): constants and factories.
    private static let swiftUIStatics: [String: [String]] = [
        "Font": [
            "largeTitle", "title", "title2", "title3", "headline", "subheadline", "body", "callout",
            "footnote",
            "caption", "caption2", "system", "monospaced", "monospacedDigit",
        ],
        "Color": [
            "primary", "secondary", "accentColor", "red", "orange", "yellow", "green", "blue", "purple",
            "pink",
            "gray", "white", "black", "clear", "mint", "teal", "indigo", "brown", "cyan",
        ],
        "PrimitiveButtonStyle": ["automatic", "bordered", "borderedProminent", "borderless", "plain"],
        "ButtonStyle": ["automatic", "bordered", "borderedProminent", "borderless", "plain"],
        "ListStyle": ["automatic", "plain", "grouped", "insetGrouped", "inset", "sidebar"],
        "PickerStyle": ["automatic", "menu", "segmented", "inline", "wheel", "navigationLink"],
        "TextFieldStyle": ["automatic", "plain", "roundedBorder"],
        "Edge.Set": ["all", "top", "bottom", "leading", "trailing", "horizontal", "vertical"],
        "Alignment": ["center", "leading", "trailing", "top", "bottom"],
        "HorizontalAlignment": ["center", "leading", "trailing"],
        "ToolbarItemPlacement": [
            "automatic", "principal", "navigation", "status", "keyboard", "primaryAction", "secondaryAction",
            "confirmationAction", "cancellationAction", "destructiveAction", "topBarLeading",
            "topBarTrailing",
            "bottomBar",
        ],
        "VerticalAlignment": ["center", "top", "bottom", "firstTextBaseline"],
    ]

    /// The same members written without their type (`.confirmationAction`), for syntactic mode.
    static let swiftUIImplicitMembers = Set(swiftUIStatics.values.joined())

    /// Property wrappers whose reads and writes are local view state (roadmap item 4 adds the storage wrappers).
    private static let swiftUIStateOwners = ["State", "Binding", "Bindable", "Environment", "FocusState"]

    static let swiftUIDocumented: [Config.CatalogEntry] = {
        func entry(_ symbol: String) -> Config.CatalogEntry {
            Config.CatalogEntry(
                symbol: symbol, effects: [],
                reason:
                    "SwiftUI (\(swiftUISDK)): building a view or applying a modifier describes UI and runs no "
                    + "effect; closures are charged where they are written")
        }
        var out = swiftUIViews.map { entry("SwiftUI.\($0).init") }
        for owner in swiftUIModifierOwners {
            for m in swiftUIModifiers { out.append(entry("SwiftUI.\(owner).\(m)")) }
        }
        out += swiftUIStateOwners.map { entry("SwiftUI.\($0).*") }
        out += [
            "ViewBuilder", "ToolbarContentBuilder", "SceneBuilder", "LocalizedStringKey.StringInterpolation",
        ]
        .map { entry("SwiftUI.\($0).*") }
        for (owner, names) in swiftUIStatics { out += names.map { entry("SwiftUI.\(owner).\($0)") } }
        return out
    }()
}
