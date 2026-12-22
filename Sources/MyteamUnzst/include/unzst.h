#ifndef MYTEAM_UNZST_H
#define MYTEAM_UNZST_H
#include <stddef.h>
#include <stdint.h>

/// Receives the text piece by piece. Anything but 0 ends the work early.
typedef int (*unzst_sink)(void *context, const uint8_t *bytes, size_t count);

/// Unpacks Zstandard data (RFC 8878) without dictionaries. Returns the number of bytes handed over,
/// or a negative number when the data is damaged, cut off or of an unknown kind.
int64_t unzst(const uint8_t *data, size_t size, unzst_sink sink, void *context);

#endif
