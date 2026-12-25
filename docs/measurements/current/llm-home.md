# Home G tasks, passes and time through the compiler check on a 48 GB M4 Pro

Qwen4-G v8b and Muse Glimmer 1.5 with a G adapter each solved 18 of
20 fresh tasks in llama.cpp on Metal. On the 17 both solved, median
generation and check time including retries was 4.08 s for Qwen,
8.45 s for Glimmer and 7.07 s for Glimmer with DFlash-2.

In the separate native q4 harness, reading Qwen's n-gram rows on demand
reduced GPU weight buffers from 30.69 to 19.96 GiB. Both variants gave
identical answers and solved 17 of 20 tasks.

- [Dec 22, Glimmer 1.5 and Qwen4-G on Home tasks](../llm-glimmer.md)
