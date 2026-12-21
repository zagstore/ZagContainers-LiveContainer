#pragma once

#include <sys/types.h>
#include <sys/mman.h>
#include <mach/mach.h>

// Read-only symbol locations used by LiveContainer's existing sandbox mmap
// compatibility hook. This module performs lookup only; it does not patch
// dyld's fcntl/mmap implementations or alter code-signature checks.
extern void *orig_dyld_fcntl;
extern void *orig_dyld_mmap;
void searchDyldFunctions(void);
