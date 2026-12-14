///|
pub struct WasiOptions {
  cli : Bool
  stdin : Bool
  stdout : Bool
  stderr : Bool
  inherit_env : Bool
}

///|
pub fn parse_wasi(
  args : Array[String],
  grants~ : Bool,
) -> WasiOptions raise OptionError {
  let values : Map[String, Bool] = Map([])
  parse_switches("wasi", args, keys("run", "wasi"), values)
  if values.get("common") is Some(true) {
    for key in ["inherit-stdin", "inherit-stdout", "inherit-stderr"] {
      set_switch(values, key, true)
    }
  }
  let cli = values.get("cli").unwrap_or(true)
  if !cli {
    if grants {
      raise OptionError(
        "--dir, --dir-ro and --env require -S cli=y\nhelp: remove cli=n or omit the host grants",
      )
    }
    for key, enabled in values {
      if enabled {
        raise OptionError(
          "\{key}=y requires -S cli=y\nhelp: remove cli=n or disable \{key}",
        )
      }
    }
  }
  {
    cli,
    stdin: values.get("inherit-stdin").unwrap_or(cli),
    stdout: values.get("inherit-stdout").unwrap_or(cli),
    stderr: values.get("inherit-stderr").unwrap_or(cli),
    inherit_env: values.get("inherit-env").unwrap_or(false),
  }
}
