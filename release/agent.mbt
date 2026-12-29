///|
/// What launchd starts each night. It gives a program almost no
/// environment, so the agent carries what the login shell had.
pub(all) struct Agent {
  label : String
  program : FixedArray[String]
  env : FixedArray[(String, String)]
  at : @policy.Time
  log : String
}

///|
fn escape(text : String) -> String {
  text
  .replace_all(old="&", new="&amp;")
  .replace_all(old="<", new="&lt;")
  .replace_all(old=">", new="&gt;")
}

///|
/// The background session also exists when nobody is logged in at the
/// screen, and a job there loads once, never also in the login session.
pub fn Agent::plist(self : Agent) -> String {
  let program = self.program
    .iter()
    .map(word => "    <string>\{escape(word)}</string>\n")
    .collect()
    .join("")
  let env = self.env
    .iter()
    .map(pair => {
      "    <key>\{escape(pair.0)}</key><string>\{escape(pair.1)}</string>\n"
    })
    .collect()
    .join("")
  let log = escape(self.log)
  (
    $|<?xml version="1.0" encoding="UTF-8"?>
    $|<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    $|<plist version="1.0">
    $|<dict>
    $|  <key>Label</key><string>\{escape(self.label)}</string>
    $|  <key>LimitLoadToSessionType</key><string>Background</string>
    $|  <key>ProgramArguments</key>
    $|  <array>
    $|\{program}  </array>
    $|  <key>EnvironmentVariables</key>
    $|  <dict>
    $|\{env}  </dict>
    $|  <key>StartCalendarInterval</key>
    $|  <dict>
    $|    <key>Hour</key><integer>\{self.at.hour}</integer>
    $|    <key>Minute</key><integer>\{self.at.minute}</integer>
    $|  </dict>
    $|  <key>StandardOutPath</key><string>\{log}</string>
    $|  <key>StandardErrorPath</key><string>\{log}</string>
    $|</dict>
    $|</plist>
    $|
  )
}

///|
/// When a written agent starts. None for a file sendoff did not write.
pub fn scheduled(plist : String) -> @policy.Time? {
  let number = fn(key : String) -> String? {
    guard plist.split_once("<key>\{key}</key><integer>") is Some((_, rest)) &&
      rest.split_once("</integer>") is Some((value, _)) else {
      return None
    }
    Some(if value.length() == 1 { "0\{value}" } else { value.to_owned() })
  }
  guard number("Hour") is Some(hour) && number("Minute") is Some(minute) else {
    return None
  }
  @policy.time("\{hour}:\{minute}")
}
