// Messages to Objective-C objects. `MessageHarness` compiles this file, also where there is no Objective-C runtime.
import ObjectiveC

class Window: NSObject {
    @objc func close() { print("closed") }  // expect: log
    @objc func resize() {}  // expect: pure
    @objc func scale(by n: Int) {}  // expect: pure
    @objc func scale(to n: Int) { print(n) }  // expect: log
    @objc func runs(_ body: () -> Void) { body() }  // expect: pure
    @objc class func shared() { print("shared") }  // expect: log
    @objc(renamed) func plain() {}  // expect: pure

    func selfMessageOK() { perform(#selector(resize)) }  // expect: pure
    func selfMessageBad() { perform(#selector(close)) }  // expect: log
    func explicitSelfOK() { self.perform(#selector(Window.resize)) }  // expect: pure
}

class Panel: Window {}
class Base: NSObject {
    @objc func step() {}  // expect: pure
}
class Derived: Base {
    override func step() { print("step") }  // expect: log
}

func messageOK(_ w: Window) { w.perform(#selector(Window.resize)) }  // expect: pure
func messageBad(_ w: Window) { w.perform(#selector(Window.close)) }  // expect: log
func messageRenamedOK(_ w: Window) { w.perform(#selector(Window.plain)) }  // expect: pure
func messageLabelOK(_ w: Window) { w.perform(#selector(Window.scale(by:)), with: 1) }  // expect: pure
func messageLabelBad(_ w: Window) { w.perform(#selector(Window.scale(to:)), with: 1) }  // expect: log
func messageOverrideBad(_ b: Base) { b.perform(#selector(Base.step)) }  // expect: log
func messageArgumentBad(_ w: Window) { w.perform(#selector(Window.resize), with: print("x")) }  // expect: log

// The method is charged where it is named, and may be sent later or by another object.
func selectorOK() -> Selector { #selector(Window.resize) }  // expect: pure
func selectorBad() -> Selector { #selector(Window.close) }  // expect: log

// What the message runs depends on a value: the object, the selector, the block or the key.
func otherObjectBad(_ o: NSObject) { o.perform(#selector(Window.resize)) }  // expect: unknown
func inheritedNameBad(_ p: Panel) { p.perform(#selector(Window.resize)) }  // expect: unknown
func passedSelectorBad(_ w: Window, _ s: Selector) { w.perform(s) }  // expect: unknown
func namedSelectorBad(_ w: Window) { w.perform(NSSelectorFromString("resize")) }  // expect: unknown
func delayedMessageBad(_ w: Window) { w.perform(#selector(Window.resize), with: nil, afterDelay: 1) }  // expect: unknown
func blockMessageBad(_ w: Window, _ o: Any) { w.perform(#selector(Window.runs(_:)), with: o) }  // expect: unknown
func keyBad(_ w: Window) -> Any? { w.value(forKey: "title") }  // expect: unknown
func setKeyBad(_ w: Window) { w.setValue(1, forKey: "title") }  // expect: unknown
