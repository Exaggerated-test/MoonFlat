///|
test "record quoting preserves newlines, double quotes and Unicode" {
  let out = StringBuilder()
  write_record(out, ["中文", "x,y", "say \"hi\"", "a\r\nb", ""])
  assert_eq(
    out.to_string(),
    "中文,\"x,y\",\"say \"\"hi\"\"\",\"a\r\nb\",\r\n",
  )
}
