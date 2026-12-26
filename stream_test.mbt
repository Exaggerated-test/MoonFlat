///|
let order_spec =
  #|{"records":"data.orders[*].items[*]","columns":[
  #|  {"name":"id","source":"parent.info.id","type":"number"},
  #|  {"name":"name","source":"item.name","type":"string"}
  #|]}

///|
let simple_spec =
  #|{"records":"[*]","columns":[{"name":"x","source":"item.x"}]}

///|
fn session(
  config : StringView,
) -> (@moonflat.Stream, Array[String], Array[String]) raise {
  let rows = []
  let errors = []
  let stream = @moonflat.Stream::create(config, csv=row => rows.push(row), problem=(
    pointer,
    reason,
  ) => errors.push(pointer + ":" + reason))
  (stream, rows, errors)
}

///|
test "emit a late-bound parent before receiving the next record or EOF" {
  let (stream, rows, errors) = session(order_spec)
  stream.feed(
    (
      #|{"data":{"orders":[{"items":[{"name":"x"}],"info":{"id":9007199254740993}}
    ),
  )
  assert_eq(rows, ["id,name\r\n", "9007199254740993,x\r\n"])
  stream.feed(
    (
      #|,{"items":[{},{"name":"ok"}],"info":{"id":2}}]},"more":[4,null,false]}
    ),
  )
  stream.finish()
  assert_eq(rows[2], "2,ok\r\n")
  assert_eq(errors, ["/data/orders/1/items/0/name:missing"])
}

///|
test "every split point preserves escaped quotes, nesting, keys and numbers" {
  let input =
    #| {"skip":[true, null, -1.24e-10, {"data":"[]{}"}],"d\u0061ta":{"orders":[
    #| {"items":[{"name":"x\"},[\\\uD83C\uDF19"},{"name":null}],"info":{"id":-1.20e+3}}
    #| ],"ignored":"\\"},"tail":false}
  for i in 0..<=input.length() {
    let (stream, rows, errors) = session(order_spec)
    stream.feed(input[0:i])
    stream.feed("")
    stream.feed(input[i:])
    stream.finish()
    assert_eq(rows, ["id,name\r\n", "-1.20e+3,\"x\"\"},[\\🌙\"\r\n"])
    assert_eq(errors, ["/data/orders/0/items/1/name:null"])
  }
}

///|
test "single-character chunks and malformed individual record shapes" {
  let (stream, rows, errors) = session(simple_spec)
  let input =
    #| [ true , 4e+2, null, "x", [], {"x": false}, {"x": -0} ]
  for i in 0..<input.length() {
    stream.feed(input[i:i + 1])
  }
  stream.finish()
  assert_eq(rows, ["x\r\n", "false\r\n", "-0\r\n"])
  assert_eq(errors.length(), 5)
  assert_eq(errors[4], "/4:expected object")
}

///|
fn must_fail(spec : StringView, input : StringView) -> Unit raise {
  let (s, _, _) = session(spec)
  let accepted = try {
    for i in 0..<input.length() {
      s.feed(input[i:i + 1])
    }
    s.finish()
    true
  } catch {
    _ => false
  }
  if accepted {
    fail("invalid document accepted: \{input}")
  }
  let reused = try {
    s.feed("")
    true
  } catch {
    _ => false
  }
  assert_false(reused)
}

///|
test "validate envelope and ignored branches as strictly as selected records" {
  for
    input in [
      "", "{", "{}", "[]", "{\"data\":1}", "{\"data\":{\"orders\":{}}}", "{\"data\":{\"orders\":[],}}",
      "{\"data\":{\"orders\":[]}}{}", "{\"data\":{\"orders\":[]},\"d\\u0061ta\":0}",
      "{\"data\":{\"orders\":[]},\"a\":{\"b\":1,\"b\":2}}", "{\"data\":{\"orders\":[]},\"a\":01}",
      "{\"data\":{\"orders\":[]},\"a\":[1,]}", "{\"data\":{\"orders\":[]},\"a\":tru}",
      "{\"a\":true \"data\":{\"orders\":[]}}", "{\"data\":{\"orders\":[]} \"foo\"}",
      "{\"data\":{\"orders\":[]},\"bad\":\"\\uD800\"}", "{\"data\" {\"orders\":[]}}",
      "{\"data\":{\"orders\":[]},\"ignored\":[}",
    ] {
    must_fail(order_spec, input)
  }
  for
    input in [
      "[", "[1,", "[1,]", "[,]", "[001]", "[{} {}]", "[{\"x\":1,\"x\":2}]", "[{\"x\":1]",
      "[\"bad\\r", "[{\"x\":tru}]", "[{\"x\":1}",
    ] {
    must_fail(simple_spec, input)
  }
}

///|
test "empty array emits only a header, closing a stream is final" {
  let (s, rows, errors) = session(order_spec)
  s.feed("{\"data\":{\"orders\":[]}}   ")
  s.finish()
  assert_eq(rows, ["id,name\r\n"])
  assert_eq(errors.length(), 0)
  let reopened = try {
    s.finish()
    true
  } catch {
    _ => false
  }
  assert_false(reopened)
}

///|
test "record limit and nesting depth hold across input chunks" {
  let spec =
    #|{"records":"[*]","columns":[{"name":"x","source":"item.x"}],"max_record_units":7,"max_depth":2}
  let (s, rows, _) = session(spec)
  s.feed("[{\"x\":")
  s.feed("1},{\"x\":2}]")
  s.finish()
  assert_eq(rows, ["x\r\n", "1\r\n", "2\r\n"])
  must_fail(spec, "[{\"x\":10}]")
  must_fail(spec, "[[[]]]")
  must_fail(spec, "[\"abcdefgh\"]")
  must_fail(spec, "[12345678]")
}
