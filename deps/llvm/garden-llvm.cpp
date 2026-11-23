// The release SDK needs two operations: compile the C emitted by lang and
// link its object with the SDK's runtime. The upstream programs stay on the
// build Mac, where packaging compares this path against their ELF output.
#include "clang/CodeGen/CodeGenAction.h"
#include "clang/Frontend/CompilerInstance.h"
#include "clang/Frontend/TextDiagnosticBuffer.h"
#include "lld/Common/Driver.h"
#include "llvm/Support/TargetSelect.h"
#include <cstring>

LLD_HAS_DRIVER(elf)

static int compile(const char *source, const char *output) {
  LLVMInitializeAArch64TargetInfo();
  LLVMInitializeAArch64Target();
  LLVMInitializeAArch64TargetMC();
  LLVMInitializeAArch64AsmPrinter();
  LLVMInitializeAArch64AsmParser();
  const char *args[] = {
#include "cc1.inc"
    "-o", output, source
  };
  clang::DiagnosticOptions options;
  auto *messages = new clang::TextDiagnosticBuffer;
  clang::DiagnosticsEngine diagnostics(clang::DiagnosticIDs::create(), options, messages);
  auto invocation = std::make_shared<clang::CompilerInvocation>();
  bool ok = clang::CompilerInvocation::CreateFromArgs(*invocation, args, diagnostics);
  clang::CompilerInstance compiler(std::move(invocation));
  compiler.createVirtualFileSystem();
  compiler.createDiagnostics();
  messages->FlushDiagnostics(compiler.getDiagnostics());
  clang::EmitObjAction action;
  return ok && compiler.ExecuteAction(action) ? 0 : 1;
}

int main(int argc, char **argv) {
  if (argc == 6 && !strcmp(argv[1], "cc") && !strcmp(argv[2], "-c") && !strcmp(argv[4], "-o"))
    return compile(argv[3], argv[5]);
  if (argc >= 5 && !strcmp(argv[1], "link") && !strcmp(argv[argc - 2], "-o")) {
    llvm::SmallVector<const char *> args = {
      "ld.lld", "-m", "aarch64elf", "--gc-sections", "--oformat=binary", "-T", "cell/cell.ld"
    };
    for (int i = 2; i < argc - 2; ++i) {
      if (argv[i][0] == '-' || !llvm::StringRef(argv[i]).ends_with(".o")) {
        llvm::errs() << "garden-llvm: expected a cell object: " << argv[i] << "\n";
        return 1;
      }
      args.push_back(argv[i]);
    }
    args.append({"-o", argv[argc - 1]});
    return lld::elf::link(args, llvm::outs(), llvm::errs(), true, false) ? 0 : 1;
  }
  llvm::errs() << "usage: garden-llvm cc -c source.c -o cell.o | link objects... -o cell.bin\n";
  return 1;
}
