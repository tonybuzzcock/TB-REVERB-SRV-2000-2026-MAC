// SrvClap.h
// The three entry functions clap-wrapper links into every format.

#pragma once

bool tbsrv2000_entry_init (const char* pluginPath);
void tbsrv2000_entry_deinit();
const void* tbsrv2000_entry_get_factory (const char* factoryId);
