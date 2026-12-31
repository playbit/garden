-- The Gardens that this one knows, and the page on which two people pair theirs
-- (docs/pairing.md). The cell with the port does the work (sys.home.link).
--
-- What gives another Garden something takes a person's press: to look for one,
-- to choose it and to say that the symbols match. So does a name, since a person
-- shares by it. An agent can press the rest.

-- A picture and its word for each of the 64 symbols, so that two people can
-- also compare them on the phone. Never reorder them, since both ends count.
const PICTURES str = "🐶 🐱 🦁 🐴 🦄 🐷 🐘 🐰 🐼 🐓 🐧 🐢 🐟 🐙 🦋 🐌 🐝 🦉 🌷 🌳 🌵 🍄 🌏 🌙 🔥 🌈 🍌 🍎 🍓 🌽 🍕 🎂 🧀 🥕 🤖 👻 👑 🎩 ☔ ⌛ ⏰ 🎁 💡 📕 🔑 🔒 🔨 🧲 📷 🎈 🎲 🚂 🚲 🚜 🚀 ⛵ ⛺ 🏆 ⚽ 🎸 🥁 🔔 ⚓ 🎧"

const WORDS str = "Dog Cat Lion Horse Unicorn Pig Elephant Rabbit Panda Rooster Penguin Turtle Fish Octopus Butterfly Snail Bee Owl Tulip Tree Cactus Mushroom Globe Moon Fire Rainbow Banana Apple Strawberry Corn Pizza Cake Cheese Carrot Robot Ghost Crown Hat Umbrella Hourglass Clock Gift Lamp Book Key Lock Hammer Magnet Camera Balloon Dice Train Bicycle Tractor Rocket Boat Tent Trophy Ball Guitar Drum Bell Anchor Headphones"

fn nth words str, n int -> str = {
  var start = 0
  var left = n
  for i in 0..words.len {
    if words[i] != 32 then continue
    if left == 0 then return words[start..i]
    left = left - 1
    start = i + 1
  }
  words[start..words.len]
}

fn text a str, b str, c str -> buffer 128 byte = {
  var t = buffer 128 byte
  data.add128 (ref t) a
  data.add128 (ref t) b
  data.add128 (ref t) c
  t
}

-- A press that has to be a person's.
fn person key int, label str, icon std.ui.icons.Icon, primary bool -> bool = {
  let p = files.pushed key label icon primary
  if !p.clicked || files.locked () then return false
  if p.written then print "home: only a person can pair Gardens\n"
  !p.written
}

fn tell act link.Act, friend u64 = {
  let _ = link.put { act = act, friend = friend, symbols = link.news.symbols }
  std.ui.again ()
}

fn view pane ref files.Browser = {
  use std.ui
  if link.given.out then { } else return
  files.rule ()
  ui.box { w = ui.FILL, pad = 8, gap = 8 } {
    ui.title "Paired Gardens" look.colors.text
    if !link.linked || link.news.safe == link.Unasked then return ui.para "Starting..." look.colors.quiet
    if link.news.safe == link.Shut then return ui.para "Unlock this Garden's vault first. It keeps what two Gardens know each other by." look.colors.quiet
    if link.news.safe == link.Broken then return ui.para "This Garden's vault cannot keep pairings now, so it can pair with nobody." look.colors.quiet
    if link.news.page == link.Closed || link.news.page == link.Met then list pane else meeting ()
  }
}

fn list pane ref files.Browser = {
  use std.ui std.ui.icons
  let n = ref link.news
  if n.page == link.Met then {
    let i = link.friend n.met
    if i >= 0 then ui.para (text "Paired with " n.friends[i].name ". Rename it to something you will know it by. It gets only the projects that you share.") look.colors.text
  } else if n.why != link.Fine then ui.para (reason n.why) look.colors.text
  if n.friends.len == 0 then ui.para "Pair with another person's Garden to share projects with it." look.colors.quiet
  for i in 0..n.friends.len {
    let f = n.friends[i]
    ui.key (400 + i)
    ui.box { w = ui.FILL, h = 32, row = true, gap = 8, across = ui.Center } {
      look.icon icons.Window look.colors.text
      files.caption f.name look.colors.text
      ui.label (if n.live == f.id then "Connected" else "Not connected") look.colors.quiet 11 false
      ui.rect { w = ui.FILL }
      if pane.editing == files.Browse then {
        if person 1 "Pair Again" icons.Reload false then tell link.Enter f.id
        if person 2 "Rename..." icons.Rename false then edit pane files.RenameGarden f.id f.name
        if files.button 3 "Forget..." icons.Cross false then edit pane files.ForgetGarden f.id ""
      }
    }
  }
  ui.box { row = true } {
    if person 60 "Pair with a Garden..." icons.Plus true then tell link.Enter 0
  }
}

fn edit pane ref files.Browser, action files.Action, friend u64, name str = {
  pane.friend = friend
  files.edit pane action name
}

fn reason why link.Why -> str = match why {
  link.TooMany => "Three attempts did not end in a pairing. Somebody may be interfering. Pair again when both of you are sure who is there."
  link.Silent => "The other Garden did not answer. Its page has to be open too."
  link.Ended => "This attempt ended without a pairing. Nothing was kept."
  link.Unchanged => "The vault could not keep the last change. The Gardens below are as they were."
  link.Unkept => "The vault could not keep the new pairing. The other Garden may show it, but it does not work."
  link.Unforgotten => "The vault could not forget that Garden, so it still knows this one. No project is shared with it. Try again."
  link.NoRoom => "This Garden knows as many others as it can. Forget one first."
  _ => ""
}

-- Both people have this open. The symbols are only here while this end waits
-- for a press on them.
-- Without a network the emoji may not have arrived. The words say the same.
-- The height stays, so that a late font does not move the buttons.
fn meeting = {
  use std.ui std.ui.icons
  let n = ref link.news
  if n.again != 0 then ui.para (text "Pairing again with " (whose n.again) ".") look.colors.text
  ui.para (text "This is " n.name ". Open this page on the other Garden too.") look.colors.text
  if n.why != link.Fine then ui.para (reason n.why) look.colors.text
  if n.page == link.Compare || n.page == link.Pressed then {
    ui.para (if n.page == link.Compare then "Do both screens show the same four words, in the same order?" else "Waiting for the person at the other Garden...") look.colors.text
    let drawn = std.text.noto.FONT.len > 0
    ui.box { row = true, gap = 12 } {
      for i in 0..4 {
        ui.key i
        ui.box { w = 88, h = 56, gap = 4, along = ui.Center, across = ui.Center } {
          if drawn then ui.label (nth PICTURES (int n.symbols[i])) look.colors.text 32 false
          ui.label (nth WORDS (int n.symbols[i])) look.colors.text (if drawn then 12 else 15) false
        }
      }
    }
    ui.box { row = true, gap = 6 } {
      if n.page == link.Compare && person 61 "They Match" icons.Checkmark true then tell link.Match 0
      if files.button 62 (if n.page == link.Compare then "They Don't" else "Cancel") icons.Cross false then tell link.Differ 0
    }
    return
  }
  if n.page == link.Stopped then {
    ui.para "To try once more, press Look Again on both Gardens." look.colors.text
    ui.box { row = true, gap = 6 } {
      if person 65 "Look Again" icons.Reload true then tell link.Look 0
      if files.button 64 "Stop Looking" icons.Cross false then tell link.Leave 0
    }
    return
  }
  if n.there.len == 0 then ui.para "Looking for another Garden..." look.colors.quiet else ui.para (text n.there " is here." (if n.page == link.Calling then " Connecting..." else " One of you has to choose the other.")) look.colors.text
  ui.box { row = true, gap = 6 } {
    if n.there.len > 0 && n.page == link.Waiting then {
      if person 63 (text "Pair with " n.there "") icons.CablePlug true then tell link.Choose 0
    }
    if files.button 64 "Stop Looking" icons.Cross false then tell link.Leave 0
  }
}

-- What the dialogs over the page ask for.
fn submit pane ref files.Browser = {
  if link.friend pane.friend < 0 then return projects.tell pane "Home does not know that Garden now. Try again." else {
    var order = link.Order { act = (if pane.editing == files.RenameGarden then link.Rename else link.Forget), friend = pane.friend }
    let name = pane.input[0..pane.field.len]
    if pane.editing == files.RenameGarden then {
      if !projects.valid name || name.len > link.NAME then return projects.tell pane "Use one name of at most 40 bytes, without a slash."
      for b in name { push order.name b }
    } else projects.forget pane.friend
    if !link.put order then return projects.tell pane "Home could not do that now. Try again."
  }
  pane.editing = files.Browse
  if frame.front () == pane.window then std.ui.letgo ()
  std.ui.again ()
}

-- The name of a Garden in a question.
fn whose friend u64 -> str = {
  let i = link.friend friend
  if i < 0 then "a Garden you forgot" else link.news.friends[i].name
}
