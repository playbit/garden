fn perform source str, out ref buffer byte, service opt wchan Request -> int, int = {
  if service then panic "unexpected service"
  let start = cpuTicks ()
  let status = sys.compiler.reader.read source out
  return status, cpuTicks () - start
}
