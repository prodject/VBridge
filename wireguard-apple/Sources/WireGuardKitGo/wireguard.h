/* SPDX-License-Identifier: MIT
 *
 * Copyright (C) 2018-2023 WireGuard LLC. All Rights Reserved.
 */

#ifndef WIREGUARD_H
#define WIREGUARD_H

#include <sys/types.h>
#include <stdint.h>
#include <stdbool.h>

typedef void(*logger_fn_t)(void *context, int level, const char *msg);
typedef void(*vbridge_logger_fn_t)(int level, const char *msg);
typedef void(*captcha_fn_t)(void *context, const char *msg);
extern void wgSetLogger(void *context, logger_fn_t logger_fn);
extern int wgTurnOn(const char *settings, int32_t tun_fd);
extern void wgTurnOff(int handle);
extern int64_t wgSetConfig(int handle, const char *settings);
extern char *wgGetConfig(int handle);
extern void wgBumpSockets(int handle);
extern void wgDisableSomeRoamingForBrokenMobileSemantics(int handle);
extern const char *wgVersion();

extern int32_t VBridgeWGStartVKBootstrap(const char *jsonConfig);
extern char *VBridgeWGGetStats(int32_t tunnelHandle);
extern char *VBridgeShareControl(const char *request);
extern int32_t VBridgeWGWaitBootstrapReady(int32_t handle, int32_t timeoutMs);
extern char *VBridgeWGGetBootstrapError(int32_t handle);
typedef int32_t(*vbridge_dion_save_fn_t)(const char *json);
extern int32_t VBridgeWGSetDIONAuthorization(const char *json, vbridge_dion_save_fn_t saveCallback);
extern int32_t VBridgeWGAttachWireGuard(int32_t handle, const char *settings, int32_t tun_fd);
extern void VBridgeWGTurnOff(int32_t handle);
extern char *VBridgeWGGetConfig(int32_t handle);
extern char *VBridgeWGWaitWrapAProvision(int32_t handle, int32_t timeoutMs);
extern char *VBridgeWGWaitCSQTTProvision(int32_t handle, int32_t timeoutMs);
extern char *VBridgeWGGetCSQTTError(int32_t handle);
extern int32_t VBridgeWGAttachCSQTT(int32_t handle, int32_t tun_fd);
extern void VBridgeWGSetLogger(vbridge_logger_fn_t logger_fn);
extern void VBridgeWGPause(int32_t handle);
extern void VBridgeWGResume(int32_t handle);
extern void VBridgeWGWakeHealthCheck(int32_t handle);
extern void VBridgeWGPathChanged(int32_t handle);
extern void VBridgeWGPathInTransition(int32_t handle);
extern void VBridgeWGLogPathSnapshot(int32_t handle, char *label);
extern int32_t VBridgeWGValidateVKSession(const char *header);
extern char *VBridgeWGGetVKAuthError(void);
extern void VBridgeWGSetVKCookieAuth(int32_t enabled, const char *header, const char *linksJSON);
extern char *VBridgeWGProbeVKCreds(
    const char *linkID,
    const char *vkHostIPsJSON,
    const char *savedSID,
    const char *savedKey,
    const char *savedToken1,
    const char *savedClientID,
    double savedTs,
    double savedAttempt
);
extern void VBridgeWGSetLogFilePath(const char *path);
extern void VBridgeWGSetTimezoneOffset(int offsetSeconds);
extern char *VBridgeWGGetTURNServerIP(int32_t handle);
extern char *VBridgeWGDeployServer(const char *jsonConfig);
extern char *VBridgeWGServerAdmin(const char *jsonConfig);
extern char *VBridgeWGCSQTTAdmin(const char *jsonConfig);
extern char *VBridgeWGSRTPAdmin(const char *jsonConfig);
extern char *VBridgeWGFetchSubscription(const char *jsonConfig);
extern char *VBridgeWGProbeServers(const char *jsonConfig);
extern char *VBridgeWGServerOutbound(const char *jsonConfig);
extern void VBridgeWGFreeCString(char *ptr);

typedef void (*libxray_sockcallback)(uintptr_t fd, void* ctx);
extern char *LibXrayCutGeoData(const char *datDir, const char *dstDir, const char *cutCodePath);
extern char *LibXrayLoadGeoData(const char *datDir, const char *name, const char *geoType);
extern char *LibXrayPing(const char *datDir, const char *configPath, int timeout, const char *url, const char *proxy);
extern char *LibXrayQueryStats(const char *server, const char *dir);
extern char *LibXrayCustomUUID(const char *text);
extern char *LibXrayTestXray(const char *datDir, const char *configPath);
extern char *LibXrayRunXray(const char *datDir, const char *configPath, int64_t maxMemory);
extern char *LibXrayStopXray();
extern char *LibXrayXrayVersion();
extern char* LibXraySetSockCallback(libxray_sockcallback cb, void* ctx);

extern void StartProxy(
    const char *link,
    const char *peerAddrStr,
    const char *localAddrStr,
    int n,
    int credsGroupSize,
    int manualCaptcha,
    const char *turnHost,
    const char *turnPort,
    int useUdp
);
extern void StopProxy(void);
extern int ProxyIncreaseThreads(int delta);
extern void ProxySetLogger(void *context, logger_fn_t logger_fn);
extern void ProxySetCaptchaCallback(void *context, captcha_fn_t captcha_fn);
extern int ProxyWaitReady(int timeoutMs);

#endif
