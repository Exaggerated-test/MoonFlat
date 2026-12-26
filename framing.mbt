///|
/// Outside the selected array only object keys and the JSON grammar survive.
/// A nonnegative path index is the number of matched object keys. -1 means
/// this subtree cannot contain the selected array.
priv enum Container {
  ObjectFrame(Int32, Map[String, Bool])
  ArrayFrame(Bool)
}

///|
priv enum Expect {
  Value(Int32)
  Key(Bool)
  Colon(Int32)
  Element(Bool)
  Separator
}

///|
/// A capture is either an object key, an ignored scalar, or a complete
/// element of the first selected array. The standard parser validates it.
priv enum Capture {
  ObjectKey
  Ignored
  Selected
}

///|
priv struct Framer {
  prefix : Array[String]
  limit : Int32
  max_depth : Int32
  stack : Array[Container]
  mut expect : Expect
  mut found : Bool
  mut index : Int64
  mut capture : Capture?
  mut depth : Int32
  mut quoted : Bool
  mut escaped : Bool
  mut bare : Bool
  partial : StringBuilder
  mut buffered : Int32
  mut key_units : Int32
  mut offset : Int64
}

///|
fn Framer::new(
  prefix : Array[String],
  limit : Int32,
  max_depth : Int32,
) -> Framer {
  {
    prefix,
    limit,
    max_depth,
    stack: [],
    expect: Value(0),
    found: false,
    index: 0L,
    capture: None,
    depth: 0,
    quoted: false,
    escaped: false,
    bare: false,
    partial: StringBuilder(),
    buffered: 0,
    key_units: 0,
    offset: 0L,
  }
}

///|
/// Bound open object keys as well as record sizes. A giant object outside
/// the selected array must not exhaust memory while checking duplicate keys.
const ENVELOPE_KEY_UNITS : Int32 = 1048576

///|
fn Framer::push(self : Framer, frame : Container) -> Unit raise {
  if self.stack.length() >= self.max_depth {
    fail("max_depth exceeded")
  }
  self.stack.push(frame)
}

///|
fn Framer::close(self : Framer) -> Unit {
  if self.stack.pop() is Some(ObjectFrame(_, keys)) {
    for key, _ in keys {
      self.key_units -= key.length() + 1
    }
  }
  self.expect = Separator
}

///|
fn Framer::start(self : Framer, capture : Capture, c : UInt16) -> Unit raise {
  self.capture = Some(capture)
  self.quoted = c == '"'
  self.depth = if c == '{' || c == '[' { 1 } else { 0 }
  self.bare = !self.quoted && self.depth == 0
  if self.bare &&
    !(c == '-' || (c >= '0' && c <= '9') || c == 't' || c == 'f' || c == 'n') {
    fail("expected a JSON value")
  }
  if self.depth + self.stack.length() > self.max_depth {
    fail("max_depth exceeded")
  }
}

///|
/// Match the prefix only down object members. Unrelated arrays and objects
/// are walked without ever materializing the entire subtree.
fn Framer::begin_value(self : Framer, path : Int32, c : UInt16) -> Unit raise {
  if path == self.prefix.length() {
    guard c == '[' else { fail("selected path must be an array") }
    self.found = true
    self.push(ArrayFrame(true))
    self.expect = Element(true)
  } else if c == '{' {
    self.push(ObjectFrame(path, Map([])))
    self.expect = Key(true)
  } else if path >= 0 {
    fail("expected an object on the path to the selected array")
  } else if c == '[' {
    self.push(ArrayFrame(false))
    self.expect = Element(true)
  } else {
    self.start(Ignored, c)
  }
}

///|
fn Framer::outside(self : Framer, c : UInt16) -> Unit raise {
  match self.expect {
    Value(path) => self.begin_value(path, c)
    Key(empty_ok) =>
      if empty_ok && c == '}' {
        self.close()
      } else if c == '"' {
        self.start(ObjectKey, c)
      } else {
        fail("expected an object key")
      }
    Colon(path) => {
      guard c == ':' else { fail("expected a colon") }
      self.expect = Value(path)
    }
    Element(empty_ok) =>
      if empty_ok && c == ']' {
        self.close()
      } else if self.stack.last() is Some(ArrayFrame(true)) {
        self.start(Selected, c)
      } else {
        self.begin_value(-1, c)
      }
    Separator =>
      match (self.stack.last(), c) {
        (None, _) => fail("trailing data after the document")
        (Some(ObjectFrame(_, _)), '}') | (Some(ArrayFrame(_)), ']') =>
          self.close()
        (Some(ObjectFrame(_, _)), ',') => self.expect = Key(false)
        (Some(ArrayFrame(_)), ',') => self.expect = Element(false)
        _ => fail("expected a comma or a closing delimiter")
      }
  }
}

///|
/// Only locate record boundaries here. The core JSON parser subsequently
/// checks matching delimiters, string escapes, number grammar and object keys.
fn Framer::advance(self : Framer, c : UInt16) -> Bool raise {
  if self.quoted {
    if self.escaped {
      self.escaped = false
    } else if c == '\\' {
      self.escaped = true
    } else if c == '"' {
      self.quoted = false
      return self.depth == 0
    }
  } else if c == '"' {
    self.quoted = true
  } else if c == '[' || c == '{' {
    self.depth += 1
    if self.depth + self.stack.length() > self.max_depth {
      fail("max_depth exceeded")
    }
  } else if c == ']' || c == '}' {
    self.depth -= 1
    return self.depth == 0
  }
  false
}

///|
fn Framer::dispatch(
  self : Framer,
  tail : StringView,
  emit : (Json, Int64) -> Unit,
) -> Unit raise {
  let token = if self.buffered == 0 {
    tail
  } else {
    self.partial.write_view(tail)
    let joined = self.partial.to_string()
    self.partial.reset()
    self.buffered = 0
    joined[:]
  }
  let json = @json.parse(
    token,
    reject_duplicate_keys=true,
    preserve_number_repr=true,
  )
  match self.capture {
    Some(ObjectKey) => {
      guard json is String(key) else { fail("invalid object key") }
      guard self.stack.last() is Some(ObjectFrame(path, keys)) else {
        fail("unexpected key")
      }
      if keys.contains(key) {
        fail("duplicate object key")
      }
      self.key_units += key.length() + 1
      if self.key_units > ENVELOPE_KEY_UNITS {
        fail("object key budget exceeded")
      }
      keys[key] = true
      let next = if path >= 0 && self.prefix[path] == key {
        path + 1
      } else {
        -1
      }
      self.expect = Colon(next)
    }
    Some(Selected) => {
      emit(json, self.index)
      self.index += 1L
      self.expect = Separator
    }
    _ => self.expect = Separator
  }
  self.capture = None
}

///|
fn json_space(c : UInt16) -> Bool {
  c == ' ' || c == '\n' || c == '\r' || c == '\t'
}

///|
/// Keep contiguous slices of a chunk. Only split tokens need a copy.
fn Framer::feed(
  self : Framer,
  chunk : StringView,
  emit : (Json, Int64) -> Unit,
) -> Unit raise {
  let mut start = 0
  let mut i = 0
  try {
    while i < chunk.length() {
      let c = chunk[i]
      if self.capture is Some(kind) {
        if self.bare && (json_space(c) || c == ',' || c == '}' || c == ']') {
          self.dispatch(chunk[start:i], emit)
          // The delimiter also belongs to the enclosing document.
          continue
        }
        let cap = if kind is ObjectKey {
          ENVELOPE_KEY_UNITS
        } else {
          self.limit
        }
        if self.buffered + (i - start) >= cap {
          fail("token exceeds max_record_units or object key budget")
        }
        if !self.bare && self.advance(c) {
          self.dispatch(chunk[start:i + 1], emit)
        }
      } else if !json_space(c) {
        start = i
        self.outside(c)
      }
      i += 1
    }
    if self.capture is Some(_) && start < i {
      self.partial.write_view(chunk[start:i])
      self.buffered += i - start
    }
  } catch {
    err =>
      fail("input near UTF-16 offset \{self.offset + i.to_int64()}: \{err}")
  }
  self.offset += i.to_int64()
}

///|
fn Framer::finish(self : Framer) -> Unit raise {
  if !self.stack.is_empty() ||
    self.capture is Some(_) ||
    !(self.expect is Separator) {
    fail("unexpected end of JSON at UTF-16 offset \{self.offset}")
  }
  if !self.found {
    fail("selected array was not found")
  }
}
