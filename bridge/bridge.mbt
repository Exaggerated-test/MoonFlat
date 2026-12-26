///|
/// Narrow JS boundary: errors are returned as strings, not thrown as
/// MoonBit objects that a Node host would be unable to format reliably.
#export_name("create")
pub fn create(
  config : String,
  csv : (String) -> Unit,
  problem : (String, String) -> Unit,
) -> (String, Bool) -> String {
  let stream = @flat.Stream::create(config, csv~, problem~) catch {
    error => {
      let message = "Invalid mapping: \{error}"
      return (_, _) => message
    }
  }
  (text, eof) => {
    try {
      stream.feed(text)
      if eof {
        stream.finish()
      }
      ""
    } catch {
      error => "Conversion failed: \{error}"
    }
  }
}
