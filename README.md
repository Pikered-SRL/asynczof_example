# GrabClipboardAsync -- Asynchronous Clipboard Monitor ZOF

A Zaiux Object File (ZOF) that runs as a persistent background task inside the implant, continuously monitoring the Windows clipboard for changes and exfiltrating new content back to the operator in real time.

---

## Table of Contents

- [What is a ZOF](#what-is-a-zof)
- [Synchronous vs Asynchronous ZOFs](#synchronous-vs-asynchronous-zofs)
- [Async ZOF Architecture](#async-zof-architecture)
- [Operational Usage](#operational-usage)

---

## What is a ZOF

A Zaiux Object File (ZOF) is a position-independent COFF object (`.x64.o`) that gets loaded and executed inline within the ZAIUX implant's process space. ZOFs are architecturally similar to Cobalt Strike's Beacon Object Files (BOFs): they are compiled as unlinked object files, cross-compiled on Linux with MinGW, and injected at runtime by the implant's COFF loader.

ZOFs do not link against the C runtime or the Windows API in the traditional sense. Instead, they rely on two mechanisms for external functionality:

1. **Zaiux-provided APIs** -- a set of implant-exported functions (memory management, string operations, module resolution, output) declared in `zofdefs.h`. These are resolved by the COFF loader at load time and route through the implant's own safe implementations (PEB walks instead of `GetModuleHandle`, stack-spoofed `LoadLibrary`, zero-on-free memory, etc.).

2. **Win32 API imports via the `MODULE$Function` convention** -- rather than importing through the standard IAT, ZOFs declare Win32 functions using the pattern:

```c
DECLSPEC_IMPORT RETURNTYPE WINAPI MODULENAME$FunctionName(params...);
```

The COFF loader resolves these symbols at load time by splitting on the `$` delimiter: the left side identifies the DLL, the right side identifies the export. This avoids IAT-based hooking by EDR products entirely.

A minimal synchronous ZOF looks like this:

```c
#include "zofdefs.h"

void go(char* args, int len) {
    ZaiuxPrintf(OUTPUT_SUCCESS, "Hello from ZOF\n");
}
```

The entry point `go` receives a raw byte buffer (`args`) and the number of arguments (`len`) from the operator console. The ZOF executes, calls `ZaiuxPrintf` to send output back, and returns. Execution is synchronous: the implant's main thread is blocked until `go` returns.

---

## Synchronous vs Asynchronous ZOFs

### Synchronous ZOFs

Standard ZOFs execute synchronously on the implant's main callback thread. When the operator issues `coffee run postex.x64.o`, the implant loads the COFF, calls `go()`, waits for it to return, and then resumes its normal sleep/callback cycle.

This model works well for short-lived tasks: enumeration, credential dumping, registry reads, one-shot actions. However, it has a fundamental limitation: **the implant cannot process new commands or call back to the team server while a synchronous ZOF is running**. A ZOF that needs to run for minutes or hours (monitoring, keylogging, waiting for an event) would effectively deadlock the implant.

### Asynchronous ZOFs

Asynchronous ZOFs solve this by running in a **dedicated background thread** managed by the implant. When the operator issues `coffee async postex.x64.o`, the implant:

1. Loads the COFF object into memory
2. Spawns a new thread with a **spoofed start address** -- the thread's recorded entry point is set to a clean, legitimate function rather than the actual ZOF code address. This prevents EDR products and tools like Process Explorer from identifying the thread's true origin by inspecting its start address. The real execution is redirected to the ZOF's `go()` function transparently.
3. Returns control to the main callback loop immediately

The implant continues sleeping, checking in with the team server, and processing new commands while the async ZOF runs independently in its own thread. Multiple async ZOFs can run concurrently and the operator can list them or stop individual tasks.

---

## Async ZOF Architecture

### The Stop Event mechanism

Asynchronous ZOFs need a cooperative shutdown mechanism. The implant cannot simply kill the threadbecause that would skip cleanup, leak handles, and potentially leave the clipboard locked or other resources in an inconsistent state.

Instead, the framework provides a signaling mechanism through ZaiuxGetStopJobEvent:

```c
HANDLE ZaiuxGetStopJobEvent(_In_ void** DispatchCtx);
```

The async module integrates it into its own wait loop using WaitForSingleObjectEx. When the operator issues a stop command, the implant signals the event and the module breaks out cleanly, releases resources, and terminates its thread:

```c
void go(char** Buffer, unsigned long Length, void** DispatchCtx) {

    g_AsyncCtx = DispatchCtx;
    HANDLE hStopEvent = ZaiuxGetStopJobEvent(DispatchCtx);

    ZaiuxDispatch(DispatchCtx, OUTPUT_SUCCESS, "[+] Async task started\n");

    while (TRUE) {

        ZaiuxDispatch(DispatchCtx, OUTPUT_RAW, "[*] Working...\n");

        DWORD Wait = KERNEL32$WaitForSingleObjectEx(hStopEvent, 5000, FALSE);

        if (Wait == WAIT_OBJECT_0) break;
        if (Wait != WAIT_TIMEOUT) break;

    }

    ZaiuxDispatch(DispatchCtx, OUTPUT_SUCCESS, "[+] Operator sent a stop request\n");
    KERNEL32$ExitThread(0);

    return;

}
```

### The Dispatch Context

The `DispatchCtx` parameter is the central mechanism that ties an async ZOF to its parent job in the implant. It is an opaque pointer (`void**`) passed by the implant when it spawns the async thread. Every call to `ZaiuxDispatch` must include this context so the implant can:

- Buffer the output and transmit it on the next callback to the team server
- Associate the output with the correct job ID in the operator's console
- Track the lifecycle of the async task (running, stopped, completed)

For ZOFs that need to send output from helper functions (not just from `go` directly), the context must be stored in a global variable:

```c
void **g_AsyncCtx __attribute__((section(".data"))) = 0;
```

This is pre-declared in `zofdefs.h`. Assigning `DispatchCtx` to `g_AsyncCtx` at the top of `go()` makes it accessible to any function in the module:

```c
void go(char** Buffer, unsigned long Length, void** DispatchCtx) {
    /* helper functions can now call ZaiuxDispatch(g_AsyncCtx, ...) */
    g_AsyncCtx = DispatchCtx;
}
```

---

## Operational Usage

Here's what it looks like in practice. 

![The operator launches the clipboard monitor as an async task and continues running commands against the implant without any interruption.](1.png)

 As soon as the target copies a database connection string, the captured content appears in real time under the Async Tasks output. The implant's main thread stays responsive throughout the entire operation. 

![Clipboard content captured in real time under "Async tasks", while the implant remains fully operational and responsive to new commands.](2.png)
