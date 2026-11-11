// Linux ABI/layout facts audited on both real 9309-level and 10097-level
// engine/server builds.  Offsets are relative to the resolved `sv` object and
// are re-proved at load time from the audited use points.

#define LINUX_SV_CACHE_BITS_OFFSET 0x248
#define LINUX_SV_CACHE_OVERFLOW_OFFSET 0x24C
#define LINUX_SV_CACHE_DATA_OFFSET 0x254
#define LINUX_SV_CACHE_CAPACITY_OFFSET 0x258

#define LINUX_MESSAGE_LENGTH_OFFSET 0x84
#define LINUX_MESSAGE_DATA_OFFSET 0x78

#define LINUX_BASELINE_SCAN_BYTES 1024
#define LINUX_SIGNON_SCAN_BYTES 528

Address g_LinuxCacheBits, g_LinuxCacheOverflow, g_LinuxCacheData;

bool LinuxCodeHasDword(Address code, int window, int value)
{
    if (code == Address_Null || window < 4 || !LinuxSpan(false, code, window, true)) return false;
    for (int offset = 0; offset + 4 <= window; offset++)
        if (LoadFromAddress(code + view_as<Address>(offset), NumberType_Int32) == value) return true;
    return false;
}

void ValidateLinuxAbi()
{
    int sv = view_as<int>(g_LinuxSv);
    g_LinuxCacheBits = view_as<Address>(sv + LINUX_SV_CACHE_BITS_OFFSET);
    g_LinuxCacheOverflow = view_as<Address>(sv + LINUX_SV_CACHE_OVERFLOW_OFFSET);
    g_LinuxCacheData = view_as<Address>(sv + LINUX_SV_CACHE_DATA_OFFSET);
    LinuxRequireSpan(false, g_LinuxCacheBits, 4, false, true, "sv.cache_bits");
    LinuxRequireSpan(false, g_LinuxCacheOverflow, 1, false, true, "sv.cache_overflow");
    LinuxRequireSpan(false, g_LinuxCacheData, 4, false, true, "sv.cache_data");

    // The audited use points must still reference the resolved object at the
    // audited offsets.  A relocated dword reference is required in each one.
    if (!LinuxCodeHasDword(g_LinuxBaseline, LINUX_BASELINE_SCAN_BYTES, sv + LINUX_SV_CACHE_OVERFLOW_OFFSET)
        || !LinuxCodeHasDword(g_LinuxBaseline, LINUX_BASELINE_SCAN_BYTES, sv + LINUX_SV_CACHE_DATA_OFFSET)
        || !LinuxCodeHasDword(g_LinuxBaseline, LINUX_BASELINE_SCAN_BYTES, sv + LINUX_SV_CACHE_CAPACITY_OFFSET))
        SetFailState("Linux ABI: SV_CreateBaseline no longer references sv cache fields; refusing protocol writes");
    if (!LinuxCodeHasDword(g_LinuxSignonData, LINUX_SIGNON_SCAN_BYTES, sv + LINUX_SV_CACHE_BITS_OFFSET))
        SetFailState("Linux ABI: SendSignonData no longer references sv cache bits; refusing protocol writes");

    // SendTable_GetCRC must be the audited 10-byte getter and must read the
    // resolved g_SendTableCRC object.
    if (LoadFromAddress(g_LinuxCrcGetter, NumberType_Int8) != 0x55
        || LoadFromAddress(g_LinuxCrcGetter + view_as<Address>(1), NumberType_Int8) != 0xA1
        || LoadFromAddress(g_LinuxCrcGetter + view_as<Address>(6), NumberType_Int8) != 0x89
        || LoadFromAddress(g_LinuxCrcGetter + view_as<Address>(7), NumberType_Int8) != 0xE5
        || LoadFromAddress(g_LinuxCrcGetter + view_as<Address>(8), NumberType_Int8) != 0x5D
        || LoadFromAddress(g_LinuxCrcGetter + view_as<Address>(9), NumberType_Int8) != 0xC3)
        SetFailState("Linux ABI: SendTable_GetCRC entry is not the audited getter");
    if (LoadFromAddress(g_LinuxCrcGetter + view_as<Address>(2), NumberType_Int32) != view_as<int>(g_LinuxCrcGlobal))
        SetFailState("Linux ABI: SendTable_GetCRC does not read g_SendTableCRC; refusing protocol writes");
}

// Called after RefreshRegions so the parsed ELF segments are cross-checked
// against the process's actual mapping permissions.
void VerifyLinuxMappedObjects()
{
    int code[11];
    code[0] = view_as<int>(g_LinuxCtor);
    code[1] = view_as<int>(g_LinuxClasses);
    code[2] = view_as<int>(g_LinuxInfos);
    code[3] = view_as<int>(g_LinuxBaseline);
    code[4] = view_as<int>(g_LinuxTables);
    code[5] = view_as<int>(g_LinuxAdmission);
    code[6] = view_as<int>(g_LinuxCrcGetter);
    code[7] = view_as<int>(g_LinuxAlloc);
    code[8] = view_as<int>(g_LinuxMessage);
    code[9] = view_as<int>(g_LinuxBits);
    code[10] = view_as<int>(g_LinuxSignonData);
    for (int i = 0; i < sizeof(code); i++)
        if (!MemorySpan(view_as<Address>(code[i]), 1))
            SetFailState("Linux code object outside readable process mapping: %08x", code[i]);
    if (!MemorySpan(g_LinuxCrcGlobal, 4, true) || !MemorySpan(g_LinuxSv, 1, true)
        || !MemorySpan(g_LinuxCacheBits, 4, true) || !MemorySpan(g_LinuxCacheOverflow, 1, true)
        || !MemorySpan(g_LinuxCacheData, 4, true))
        SetFailState("Linux CRC/sv cache globals are not in writable mapped memory");
}
