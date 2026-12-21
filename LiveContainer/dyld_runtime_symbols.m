#import <Foundation/Foundation.h>
#import <mach-o/dyld_images.h>
#import <string.h>
#import "dyld_runtime_symbols.h"

struct dyld_all_image_infos *_alt_dyld_get_all_image_infos(void);

void *orig_dyld_fcntl;
void *orig_dyld_mmap;

static const uint8_t mmapSignature[] = {0xB0, 0x18, 0x80, 0xD2, 0x01, 0x10, 0x00, 0xD4};
static const uint8_t fcntlSignature[] = {0x90, 0x0B, 0x80, 0xD2, 0x01, 0x10, 0x00, 0xD4};

static char *findDyldFunction(char *base, const uint8_t *signature, size_t length) {
    for (size_t offset = 0; offset < 0x80000; offset += 4) {
        if (base[offset] == signature[0] && memcmp(base + offset, signature, length) == 0) return base + offset;
    }
    return NULL;
}

void searchDyldFunctions(void) {
    if (orig_dyld_fcntl && orig_dyld_mmap) return;
    struct dyld_all_image_infos *imageInfos = _alt_dyld_get_all_image_infos();
    if (!imageInfos || !imageInfos->dyldImageLoadAddress) return;
    char *dyldBase = (char *)imageInfos->dyldImageLoadAddress;
    if (!orig_dyld_fcntl) orig_dyld_fcntl = findDyldFunction(dyldBase, fcntlSignature, sizeof(fcntlSignature));
    if (!orig_dyld_mmap) orig_dyld_mmap = findDyldFunction(dyldBase, mmapSignature, sizeof(mmapSignature));
}
