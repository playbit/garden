fn serve initial Boot = {
  try send initial.ready (cpuHz ())
  for job in initial.jobs {
    answer job { src result => measure src result None } { _ data dst => for b in data { push dst b } }
  }
}
