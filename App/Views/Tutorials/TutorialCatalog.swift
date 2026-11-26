import Foundation

// The five tutorials (BAUPLAN 6.6). Each is a real, printable part in about three minutes.
// Texts use plain words (6.5) and the exact names of the buttons. The plant pot (revolve + pattern)
// is not in the list: see PROJECT-LOG for the reasons.

extension Tutorial {
    static let all: [Tutorial] = [firstPart, keychain, phoneStand, boxWithLid, wallHook]

    private typealias Step = TutorialStepSpec
    private typealias Check = TutorialChecks

    // MARK: Buttons to look for (same catalog keys as the buttons themselves)

    private static let sketchButton = TutorialHint("Sketch", "pencil.and.outline")
    private static let doneButton = TutorialHint("Done", "checkmark")
    private static let extrudeButton = TutorialHint("Extrude", ToolKind.extrude.icon)
    private static let filletButton = TutorialHint("Fillet", ToolKind.fillet.icon)
    private static let chamferButton = TutorialHint("Chamfer", ToolKind.chamfer.icon)
    private static let hollowButton = TutorialHint("Hollow", ToolKind.shell.icon)
    private static let holeButton = TutorialHint("Hole", ToolKind.hole.icon)
    private static let textButton = TutorialHint("Text", ToolKind.text.icon)
    private static let printButton = TutorialHint("Print", "printer")
    private static let boxButton = TutorialHint("Shapes", "cube", "Box", ToolKind.box.icon)
    private static let moveButton = TutorialHint("Arrange", "square.on.square", "Move", ToolKind.move.icon)

    // MARK: Steps several tutorials share

    private static func extrudeText(_ mm: Int) -> LocalizedStringResource {
        "Tap Extrude, type \(mm) mm and tap Done."
    }

    private static let startSketch = Step(
        "sketch", title: "Start a sketch",
        text: "Tap Sketch to start. You will draw on the ground.",
        icon: "pencil.and.outline", hint: sketchButton, isDone: Check.sketchStarted)

    /// A sketch on the front plane, for parts that are drawn from the side.
    private static let startSideSketch = Step(
        "sketch", title: "Sketch the side view",
        text: "Tap Sketch. In the panel, set Plane to Front (XZ): you draw the part from the side.",
        icon: "pencil.and.outline", hint: sketchButton, isDone: Check.sketchStarted)

    private static let finishSketch = Step(
        "finishSketch", title: "Finish the sketch",
        text: "Tap Done at the top. The area you drew is then selected.",
        icon: "pencil.and.outline", hint: doneButton, isDone: Check.sketchFinished)

    private static let export = Step(
        "print", title: "Get it ready to print",
        text: "Tap Print. Check that all is green, then export the file for your slicer.",
        icon: "printer", hint: printButton, isDone: Check.printShown)

    // MARK: 1 · Your first part

    /// Sketch, rectangle, extrude, fillet, print. The texts are the ones of the original tutorial.
    static let firstPart = Tutorial(
        id: "firstPart",
        title: "Your first part",
        summary: "A block with a rounded edge: sketch it, make it solid, get it ready to print.",
        icon: "cube",
        minutes: 2,
        steps: [
            startSketch,
            Step("rectangle", title: "Draw a rectangle",
                 text: "Pick Rectangle, then tap two opposite corners on the grid.",
                 icon: "rectangle", hint: TutorialHint("Rectangle", SketchTool.rectangle.icon),
                 isDone: Check.closedShape),
            Step("finishSketch", title: "Finish the sketch",
                 text: "Tap a side to type its exact length if you like. Then tap Done at the top.",
                 icon: "pencil.and.outline", hint: doneButton, isDone: Check.sketchFinished),
            Step("extrude", title: "Make it solid",
                 text: "The area is selected. Tap Extrude in the bar at the bottom.",
                 icon: ToolKind.extrude.icon, hint: extrudeButton, isDone: Check.using(.extrude, .extrude)),
            Step("height", title: "Set the height",
                 text: "Drag the blue arrow up or type a height, then tap Done.",
                 icon: ToolKind.extrude.icon, hint: doneButton, isDone: Check.applied(.extrude)),
            Step("fillet", title: "Round an edge",
                 text: "Tap one edge of the block, then tap Fillet and Done.",
                 icon: ToolKind.fillet.icon, hint: filletButton, isDone: Check.made(.fillet, .chamfer)),
            Step("print", title: "Get it ready to print",
                 text: "Tap Print at the top right to check your part and export it for your slicer.",
                 icon: "printer", hint: printButton, isDone: Check.printShown),
        ],
        doneTitle: "You made your first part!",
        doneText: "Everything stays editable: tap any step in the timeline to change it.")

    // MARK: 2 · Keychain with your name

    /// A slot-shaped tag with a ring hole drawn in the sketch, a soft edge and raised letters.
    /// The edge is rounded before the text goes on, so the letters can't get in the fillet's way.
    static let keychain = Tutorial(
        id: "keychain",
        title: "Keychain with your name",
        summary: "A name tag with a hole for the key ring and raised letters.",
        icon: "tag",
        minutes: 3,
        steps: [
            startSketch,
            Step("tag", title: "Draw the tag",
                 text: "Pick Slot. Tap two points about 40 mm apart, then move away and tap once more for the width. A rectangle works too.",
                 icon: SketchTool.slot.icon, hint: TutorialHint("Slot", SketchTool.slot.icon),
                 isDone: Check.closedShape),
            Step("ring", title: "Add the ring hole",
                 text: "Pick Circle. Tap inside the tag near one end, then tap a little further out. A closed shape inside another one becomes a hole.",
                 icon: SketchTool.circle.icon, hint: TutorialHint("Circle", SketchTool.circle.icon),
                 passable: true, isDone: Check.ringHole),
            finishSketch,
            Step("extrude", title: "Make it solid", text: extrudeText(3),
                 icon: ToolKind.extrude.icon, hint: extrudeButton, isDone: Check.made(.extrude)),
            Step("fillet", title: "Round the top edge",
                 text: "Tap the outer edge on top, then Fillet. Type 1 mm and tap Done.",
                 icon: ToolKind.fillet.icon, hint: filletButton, isDone: Check.made(.fillet, .chamfer)),
            Step("text", title: "Write your name",
                 text: "Tap the top face, then Text. Type your name in the panel, set Size so it fits, and tap Done.",
                 icon: ToolKind.text.icon, hint: textButton, isDone: Check.made(.text)),
            export,
        ],
        doneTitle: "Your keychain is ready!",
        doneText: "Change the name any time: tap the Text step in the timeline.")

    // MARK: 3 · Phone stand

    /// A wedge drawn from the side with typed sizes and a typed angle, then given its width.
    static let phoneStand = Tutorial(
        id: "phoneStand",
        title: "Phone stand",
        summary: "Draw the side view with exact sizes and an angle, then give it width.",
        icon: "iphone",
        minutes: 4,
        steps: [
            startSideSketch,
            Step("outline", title: "Draw the outline",
                 text: "Pick Line. Draw a flat base, a short lip up at the front and a long back that leans. Tap the first point again to close the shape. It need not be exact yet.",
                 icon: SketchTool.line.icon, hint: TutorialHint("Line", SketchTool.line.icon),
                 isDone: Check.closedShape),
            Step("sizes", title: "Type the sizes",
                 text: "Pick Dimension. Tap the base and type 80. Tap the lip and type 12. The shape follows your numbers.",
                 icon: SketchTool.dimension.icon, hint: TutorialHint("Dimension", SketchTool.dimension.icon),
                 passable: true, isDone: Check.sizeTyped),
            Step("angle", title: "Set the angle",
                 text: "Still with Dimension: tap the base, then the leaning back, and type 70. Now it leans at exactly 70°.",
                 icon: "angle", hint: TutorialHint("Dimension", SketchTool.dimension.icon),
                 passable: true, isDone: Check.angleTyped),
            finishSketch,
            Step("extrude", title: "Give it width", text: extrudeText(60),
                 icon: ToolKind.extrude.icon, hint: extrudeButton, isDone: Check.made(.extrude)),
            Step("fillet", title: "Soften the top",
                 text: "Tap the top edge of the back, then Fillet. Type 2 mm and tap Done. Rounded edges are kinder to your phone.",
                 icon: ToolKind.fillet.icon, hint: filletButton, isDone: Check.made(.fillet, .chamfer, .mirror)),
            export,
        ],
        doneTitle: "Your phone stand is ready!",
        doneText: "Want it steeper? Tap the sketch in the timeline and type a new angle.")

    // MARK: 4 · Box with a lid

    /// Two bodies that fit: a hollow box 60 × 40 × 30 and a cap that slips over it. The cap is
    /// 60 + 2 × 2 (its walls) + 2 × 0.2 (air) = 64.4 mm wide, so there is a 0.2 mm gap on every side.
    static let boxWithLid = Tutorial(
        id: "boxWithLid",
        title: "Box with a lid",
        summary: "Two parts that fit: hollow out a box and make a lid with a small gap.",
        icon: "shippingbox",
        minutes: 3,
        steps: [
            Step("box", title: "Make a box",
                 text: "Open Shapes and tap Box. Type 60, 40 and 30 mm for width, depth and height, then tap Done.",
                 icon: ToolKind.box.icon, hint: boxButton, isDone: Check.firstSolid),
            Step("hollow", title: "Hollow it out",
                 text: "Tap the top face, then Hollow. Set Wall to 2 mm and tap Done. The face you tapped stays open.",
                 icon: ToolKind.shell.icon, hint: hollowButton, isDone: Check.made(.shell)),
            Step("lid", title: "Add the lid",
                 text: "Open Shapes and tap Box again. The lid slips over the box: type 64.4, 44.4 and 8 mm, then tap Done. That leaves 0.2 mm of air on every side, so it slides on.",
                 icon: ToolKind.box.icon, hint: boxButton, isDone: Check.bodies(2)),
            Step("move", title: "Move the lid aside",
                 text: "Tap the lid, open Arrange and tap Move. Drag the red arrow until the two parts sit side by side, then tap Done.",
                 icon: ToolKind.move.icon, hint: moveButton, isDone: Check.made(.transform, .pattern)),
            Step("hollowLid", title: "Hollow the lid",
                 text: "Tap the top face of the lid, then Hollow. Set Wall to 2 mm and tap Done. It prints open side up: turn it over to close the box.",
                 icon: ToolKind.shell.icon, hint: hollowButton, isDone: Check.made(2, .shell)),
            Step("print", title: "Get it ready to print",
                 text: "Tap Print. Both parts are checked together and go into one file.",
                 icon: "printer", hint: printButton, isDone: Check.printShown),
        ],
        doneTitle: "Box and lid are ready!",
        doneText: "Lid too tight or too loose? Tap its Box step in the timeline and change the size by 0.1 mm.")

    // MARK: 5 · Wall hook

    /// A J-shaped hook drawn from the side, with countersunk screw holes and a bevel, then checked
    /// for overhangs and laid on its side (the way it prints without supports and holds the most).
    static let wallHook = Tutorial(
        id: "wallHook",
        title: "Wall hook",
        summary: "A strong hook with holes for screws, checked and laid flat for printing.",
        icon: "hanger",
        minutes: 4,
        steps: [
            startSideSketch,
            Step("outline", title: "Draw the hook",
                 text: "Pick Line. Draw a J seen from the side: a tall back plate, an arm at the bottom and a short lip up at the end, all about 5 mm thick. Tap the first point again to close the shape.",
                 icon: SketchTool.line.icon, hint: TutorialHint("Line", SketchTool.line.icon),
                 isDone: Check.closedShape),
            finishSketch,
            Step("extrude", title: "Give it width", text: extrudeText(20),
                 icon: ToolKind.extrude.icon, hint: extrudeButton, isDone: Check.made(.extrude)),
            Step("hole", title: "Add screw holes",
                 text: "Tap the flat front of the back plate, then Hole. One hole appears in the middle. Tap the face to add another.",
                 icon: ToolKind.hole.icon, hint: holeButton, isDone: Check.using(.hole, .hole)),
            Step("countersink", title: "Sink the screw heads",
                 text: "In the panel, set Kind to Countersink, so the screw heads sit flush. Then tap Done.",
                 icon: ToolKind.hole.icon, hint: TutorialHint("Kind", "slider.horizontal.3", "Countersink", ToolKind.hole.icon),
                 passable: true, isDone: Check.sunkHole),
            Step("chamfer", title: "Bevel an edge",
                 text: "Tap the edge at the tip of the hook, then Chamfer. Type 1 mm and tap Done.",
                 icon: ToolKind.chamfer.icon, hint: chamferButton, isDone: Check.made(.chamfer, .fillet)),
            Step("check", title: "Check the print",
                 text: "Tap Print. Orange areas hang in the air and would need supports.",
                 icon: "printer", hint: printButton, isDone: Check.printShown),
            Step("layFlat", title: "Lay it flat",
                 text: "Tap Done to close the check. Tap the big flat side of the hook, then Lay flat. On its side it prints without supports and holds much more.",
                 icon: "arrow.down.to.line", hint: TutorialHint("Lay flat", "arrow.down.to.line"),
                 isDone: Check.laidFlat),
        ],
        doneTitle: "Your wall hook is ready!",
        doneText: "Printed on its side, the layers follow the hook. That is why it holds so much.")
}
