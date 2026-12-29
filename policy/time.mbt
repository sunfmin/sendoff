///|
/// A time of day on a 24-hour clock.
#derive(Eq, Debug)
pub struct Time {
  hour : Int32
  minute : Int32
}

///|
fn clock(
  hour : Int32,
  minute : Int32,
) -> Time? where {
  proof_ensure: result => {
    match result {
      None => hour < 0 || hour >= 24 || minute < 0 || minute >= 60
      Some(t) =>
        t.hour == hour &&
        t.minute == minute &&
        0 <= t.hour &&
        t.hour < 24 &&
        0 <= t.minute &&
        t.minute < 60
    }
  },
} {
  if hour < 0 || hour >= 24 || minute < 0 || minute >= 60 {
    None
  } else {
    Some({ hour, minute, })
  }
}

///|
/// Two digits each, so the text also sorts as a time.
pub fn time(text : String) -> Time? {
  guard text.split(":").to_array() is [hour, minute] &&
    hour.length() == 2 &&
    minute.length() == 2 else {
    return None
  }
  let number = (text : StringView) => {
    component(text.strip_prefix("0").unwrap_or(text))
  }
  clock(number(hour), number(minute))
}

///|
pub fn Time::text(self : Time) -> String {
  let two = (n : Int32) => if n < 10 { "0\{n}" } else { "\{n}" }
  "\{two(self.hour)}:\{two(self.minute)}"
}

///|
/// The first full minute from an epoch second on, named with its zone.
pub fn utc(epoch : Int64) -> String {
  let minute = ((epoch + 59) / 60 % 1440).to_int()
  match clock(minute / 60, minute % 60) {
    Some(time) => time.text() + " UTC"
    None => "an unknown time"
  }
}
