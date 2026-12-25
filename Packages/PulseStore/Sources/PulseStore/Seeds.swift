import Foundation
import GRDB
import PulseCore

func seed(_ db: Database) throws {
    let questions: [(String, String, String, JournalAnswerType, String?, String)] = [
        ("alcohol", "Alcohol", "Did you drink alcohol?", .yesNo, nil, "wineglass"),
        ("caffeine", "Caffeine", "How many cups of caffeine did you have?", .number, "cups", "cup.and.saucer"),
        ("late-caffeine", "Last caffeine", "When was your last caffeinated drink?", .time, nil, "clock"),
        ("late-meal", "Late meal", "Did you eat close to bedtime?", .yesNo, nil, "fork.knife"),
        ("hydration", "Hydration", "How much water did you drink?", .number, "cups", "drop"),
        ("screen-time", "Screen time", "How long did you use a screen before bed?", .number, "min", "iphone"),
        ("meditation", "Meditation", "Did you meditate?", .yesNo, nil, "leaf"),
        ("outdoor-time", "Outdoor time", "How long were you outdoors?", .number, "min", "sun.max"),
        ("soreness", "Exercise soreness", "How sore do your muscles feel?", .rating, nil, "dumbbell"),
        ("mood", "Mood", "How is your mood this morning?", .rating, nil, "face.smiling"),
        ("stress", "Perceived stress", "How stressful was your day?", .rating, nil, "waveform.path.ecg"),
        ("illness", "Illness symptoms", "Do you feel ill?", .yesNo, nil, "thermometer"),
        ("travel", "Travel", "Did you travel today?", .yesNo, nil, "airplane"),
        ("supplements", "Supplements", "Did you take supplements?", .yesNo, nil, "pills"),
        ("note", "Note", "What else would you like to remember?", .text, nil, "note.text"),
    ]
    for (index, item) in questions.enumerated() {
        let (id, name, prompt, type, unit, symbol) = item
        let question = JournalQuestion(
            id: id, prompt: prompt, shortName: name, answerType: type,
            moment: ["soreness", "mood", "illness"].contains(id) ? .morning : .evening,
            unit: unit, symbolName: symbol, sortOrder: index)
        try db.execute(sql: "INSERT OR IGNORE INTO journal_question VALUES(?,?)", arguments: [id, try json(question)])
    }
    for exercise in library {
        try db.execute(sql: "INSERT OR IGNORE INTO exercise VALUES(?,?)", arguments: [exercise.id, try json(exercise)])
    }
}

private func lift(_ name: String, _ equipment: Equipment, _ primary: MuscleGroup, _ secondary: [MuscleGroup], _ cue: String)
    -> Exercise
{
    Exercise(
        id: name.lowercased().replacingOccurrences(of: " ", with: "-"), name: name, primaryMuscles: [primary],
        secondaryMuscles: secondary, equipment: equipment, cue: cue)
}

private let library: [Exercise] = [
    lift("Bench Press", .barbell, .chest, [.triceps, .shoulders], "Plant both feet and lower the bar to your chest."),
    lift("Incline Bench Press", .barbell, .chest, [.triceps, .shoulders], "Keep your wrists stacked above your elbows."),
    lift("Decline Bench Press", .barbell, .chest, [.triceps, .shoulders], "Lower the bar toward your lower chest."),
    lift("Dumbbell Bench Press", .dumbbell, .chest, [.triceps, .shoulders], "Bring the weights together above your chest."),
    lift(
        "Incline Dumbbell Press", .dumbbell, .chest, [.triceps, .shoulders], "Keep your shoulder blades against the bench."),
    lift("Floor Press", .dumbbell, .chest, [.triceps, .shoulders], "Pause as your upper arms touch the floor."),
    lift("Push Up", .bodyweight, .chest, [.triceps, .shoulders], "Move your shoulders and hips together."),
    lift("Incline Push Up", .bodyweight, .chest, [.triceps, .shoulders], "Keep a straight line from heels to head."),
    lift("Chest Press", .machine, .chest, [.triceps, .shoulders], "Adjust the handles to chest height."),
    lift("Dumbbell Fly", .dumbbell, .chest, [.shoulders], "Keep a soft bend in both elbows."),
    lift("Cable Fly", .cable, .chest, [.shoulders], "Sweep your hands forward in a wide arc."),
    lift("Pec Deck", .machine, .chest, [.shoulders], "Bring the pads together without shrugging."),
    lift("Pull Up", .bodyweight, .back, [.biceps, .forearms], "Draw your elbows down toward your ribs."),
    lift("Chin Up", .bodyweight, .back, [.biceps, .forearms], "Keep your palms facing you and avoid swinging."),
    lift("Inverted Row", .bodyweight, .back, [.biceps, .forearms], "Pull your chest toward the bar."),
    lift("Barbell Row", .barbell, .back, [.biceps, .forearms], "Hold your torso steady as you row."),
    lift("Pendlay Row", .barbell, .back, [.biceps, .forearms], "Reset the bar on the floor each rep."),
    lift("Single Arm Row", .dumbbell, .back, [.biceps, .forearms], "Pull the weight toward your hip."),
    lift("Chest Supported Row", .dumbbell, .back, [.biceps, .forearms], "Keep your chest on the pad throughout."),
    lift("Assisted Pull Up", .machine, .back, [.biceps, .forearms], "Let the platform rise slowly."),
    lift("Lat Pulldown", .machine, .back, [.biceps, .forearms], "Bring the handle toward your upper chest."),
    lift("Machine Row", .machine, .back, [.biceps, .forearms], "Pause with your elbows behind your torso."),
    lift("Seated Cable Row", .cable, .back, [.biceps, .forearms], "Stay tall through the return."),
    lift("Band Row", .band, .back, [.biceps, .forearms], "Pull both hands toward your waist."),
    lift("Straight Arm Pulldown", .cable, .back, [.shoulders], "Sweep the bar toward your thighs."),
    lift("Dumbbell Pullover", .dumbbell, .back, [.shoulders], "Keep your ribs down as the weight moves back."),
    lift("Overhead Press", .barbell, .shoulders, [.triceps], "Move your head through as the bar clears it."),
    lift("Push Press", .barbell, .shoulders, [.triceps], "Drive up from a short knee dip."),
    lift("Shoulder Press", .dumbbell, .shoulders, [.triceps], "Finish with the weights over your shoulders."),
    lift("Arnold Press", .dumbbell, .shoulders, [.triceps], "Rotate your palms forward as you press."),
    lift("Machine Shoulder Press", .machine, .shoulders, [.triceps], "Keep your back against the pad."),
    lift("Pike Push Up", .bodyweight, .shoulders, [.triceps], "Keep your hips high as you bend your elbows."),
    lift("Lateral Raise", .dumbbell, .shoulders, [.back], "Lead with your elbows to shoulder height."),
    lift("Cable Lateral Raise", .cable, .shoulders, [.back], "Lift out to the side without leaning."),
    lift("Rear Delt Fly", .dumbbell, .shoulders, [.back], "Spread your arms without lifting your torso."),
    lift("Band Pull Apart", .band, .shoulders, [.back], "Stretch the band across your chest."),
    lift("Face Pull", .cable, .shoulders, [.back], "Pull the rope toward your eyebrows."),
    lift("Reverse Pec Deck", .machine, .shoulders, [.back], "Reach out wide as you open your arms."),
    lift("Barbell Curl", .barbell, .biceps, [.forearms], "Keep your upper arms beside your ribs."),
    lift("Dumbbell Curl", .dumbbell, .biceps, [.forearms], "Turn your palms up as you lift."),
    lift("Hammer Curl", .dumbbell, .biceps, [.forearms], "Keep both thumbs pointing up."),
    lift("Incline Curl", .dumbbell, .biceps, [.forearms], "Let your arms hang straight down before curling."),
    lift("Concentration Curl", .dumbbell, .biceps, [.forearms], "Brace your elbow against your inner thigh."),
    lift("Preacher Curl", .machine, .biceps, [.forearms], "Keep your upper arms on the pad."),
    lift("Cable Curl", .cable, .biceps, [.forearms], "Lower the handle under control."),
    lift("Band Curl", .band, .biceps, [.forearms], "Stand evenly on the middle of the band."),
    lift("Dip", .bodyweight, .triceps, [.chest, .shoulders], "Keep your elbows tracking back."),
    lift(
        "Diamond Push Up", .bodyweight, .triceps, [.chest, .shoulders], "Place your hands close together below your chest."),
    lift(
        "Close Grip Bench Press", .barbell, .triceps, [.chest, .shoulders], "Use a shoulder width grip and tuck your elbows."
    ),
    lift("Triceps Pushdown", .cable, .triceps, [], "Pin your elbows to your sides as you extend."),
    lift("Rope Extension", .cable, .triceps, [], "Separate the rope ends near your thighs."),
    lift("Overhead Triceps Extension", .dumbbell, .triceps, [], "Keep your elbows pointing forward."),
    lift("Kickback", .dumbbell, .triceps, [], "Hold your upper arm still as you straighten it."),
    lift("Skull Crusher", .barbell, .triceps, [], "Bend at your elbows to lower the bar."),
    lift("Wrist Curl", .barbell, .forearms, [], "Rest your forearms on your thighs."),
    lift("Reverse Wrist Curl", .dumbbell, .forearms, [], "Lift your knuckles while keeping your palms down."),
    lift("Dead Hang", .bodyweight, .forearms, [], "Wrap your thumbs around the bar."),
    lift("Plank", .bodyweight, .core, [.shoulders], "Brace your middle and keep your hips level."),
    lift("Side Plank", .bodyweight, .core, [.shoulders], "Stack your shoulder over your elbow."),
    lift("Ab Wheel Rollout", .other, .core, [.shoulders], "Reach forward only while your back stays steady."),
    lift("Mountain Climber", .bodyweight, .core, [.shoulders], "Bring one knee forward without bouncing your hips."),
    lift("Dead Bug", .bodyweight, .core, [], "Keep your lower back against the floor."),
    lift("Crunch", .bodyweight, .core, [], "Lift your shoulder blades without pulling your neck."),
    lift("Reverse Crunch", .bodyweight, .core, [], "Curl your pelvis toward your ribs."),
    lift("Hanging Knee Raise", .bodyweight, .core, [], "Raise your knees without swinging."),
    lift("Bird Dog", .bodyweight, .core, [], "Reach opposite limbs away from each other."),
    lift("Cable Crunch", .cable, .core, [], "Bring your ribs toward your hips."),
    lift("Pallof Press", .band, .core, [], "Resist the pull as you reach forward."),
    lift("Russian Twist", .dumbbell, .core, [], "Turn your ribs with the weight."),
    lift("Back Squat", .barbell, .quadriceps, [.glutes, .core], "Keep the bar above the middle of your feet."),
    lift("Front Squat", .barbell, .quadriceps, [.glutes, .core], "Keep your elbows high through the descent."),
    lift("Goblet Squat", .kettlebell, .quadriceps, [.glutes, .core], "Hold the bell close to your chest."),
    lift("Air Squat", .bodyweight, .quadriceps, [.glutes, .core], "Track your knees over your toes."),
    lift("Bulgarian Split Squat", .dumbbell, .quadriceps, [.glutes, .core], "Drive through your front foot."),
    lift("Reverse Lunge", .dumbbell, .quadriceps, [.glutes, .core], "Step back and lower your rear knee."),
    lift("Walking Lunge", .dumbbell, .quadriceps, [.glutes, .core], "Stand tall between steps."),
    lift("Step Up", .dumbbell, .quadriceps, [.glutes, .core], "Place your entire lead foot on the box."),
    lift("Hack Squat", .machine, .quadriceps, [.glutes, .core], "Keep your heels down on the platform."),
    lift("Leg Press", .machine, .quadriceps, [.glutes, .core], "Keep your hips against the seat."),
    lift("Leg Extension", .machine, .quadriceps, [], "Pause with your legs straight."),
    lift("Wall Sit", .bodyweight, .quadriceps, [], "Rest your back flat against the wall."),
    lift("Deadlift", .barbell, .hamstrings, [.glutes, .back], "Keep the bar close to your shins."),
    lift("Romanian Deadlift", .barbell, .hamstrings, [.glutes, .back], "Push your hips back with soft knees."),
    lift("Single Leg Deadlift", .dumbbell, .hamstrings, [.glutes, .back], "Keep your hips square to the floor."),
    lift("Good Morning", .barbell, .hamstrings, [.glutes, .back], "Hinge at the hips while keeping your spine steady."),
    lift("Seated Leg Curl", .machine, .hamstrings, [], "Draw your heels down and back."),
    lift("Lying Leg Curl", .machine, .hamstrings, [], "Keep your hips pressed into the pad."),
    lift("Nordic Curl", .bodyweight, .hamstrings, [], "Lower slowly from the knees with hips extended."),
    lift("Hip Thrust", .barbell, .glutes, [.hamstrings], "Finish with your hips level and ribs down."),
    lift("Glute Bridge", .bodyweight, .glutes, [.hamstrings], "Press through your heels to lift your hips."),
    lift("Kettlebell Swing", .kettlebell, .glutes, [.hamstrings], "Drive the bell forward with your hips."),
    lift("Cable Kickback", .cable, .glutes, [.hamstrings], "Extend one leg without arching your back."),
    lift("Lateral Band Walk", .band, .glutes, [.hamstrings], "Maintain band tension between steps."),
    lift("Standing Calf Raise", .machine, .calves, [], "Rise onto the balls of both feet."),
    lift("Seated Calf Raise", .machine, .calves, [], "Lower your heels slowly between reps."),
    lift("Single Leg Calf Raise", .bodyweight, .calves, [], "Use a support to keep your balance."),
]
