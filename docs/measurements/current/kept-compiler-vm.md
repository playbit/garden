# A build with a compiler VM kept between builds

Nine tests built with `tools/programs.py`, one of them edited: 0.98 s with a kept VM,
1.25 s with a VM for the build, medians of twelve rounds. All nine edited: 1.33 and
1.83 s, ten rounds. M5 Max at a load of 23 to 48. Half a second of a build with a
kept VM is the VM reading the source tree.

- [Dec 31, a VM kept between builds](../kept-compiler-vm.md)
