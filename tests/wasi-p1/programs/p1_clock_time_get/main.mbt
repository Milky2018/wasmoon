///|
fn main {
  ignore(@p1.clock_time_get(1, 1).unwrap())

  let first_time = @p1.clock_time_get(1, 0).unwrap()

  let time = @p1.clock_time_get(1, 0).unwrap()
  @p1.check(first_time <= time)
}
