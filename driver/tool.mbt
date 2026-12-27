///|
/// Only messages written here are carried to the answer or SQLite. Program
/// errors can contain URLs, headers, output from the gate or signing tools.
priv suberror Problem {
  Problem(String)
}

///|
async fn invoke(
  dir : String,
  command : String,
  args : Array[String],
  env~ : Map[String, String] = Map([]),
  stdin~ : @process.ProcessInput = Empty,
  stdout~ : @process.ProcessOutput = Collect,
  stderr~ : @process.ProcessOutput = Discard,
) -> @process.ProcessResult {
  if command == "gh" {
    // gh must resolve this checkout, even when the caller has a default.
    env["GH_REPO"] = ""
    env["GH_PROMPT_DISABLED"] = "1"
    env["GH_DEBUG"] = ""
  }
  @process.run(
    command,
    args,
    cwd=dir,
    extra_env=env,
    stdin~,
    stderr~,
    stdout~,
    accepted_exit_code=_ => true,
  ) catch {
    _ => raise Problem("could not start \{command}")
  }
}

///|
async fn output(
  dir : String,
  command : String,
  args : Array[String],
  why : String,
) -> String {
  let ran = invoke(dir, command, args)
  guard ran.exit_code == 0 else { raise Problem(why) }
  ran.stdout_text().trim_end(chars="\r\n").to_owned()
}

///|
async fn regular(path : String) -> Bool {
  (@fs.kind(path, follow_symlink=false) == Regular) catch {
    _ => false
  }
}
