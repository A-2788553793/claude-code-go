/*
 * Android bionic does not define _PATH_TMP in <paths.h>. libandroid-shmem
 * uses this prefix only for SysV-key symlinks inside the PRoot guest rootfs.
 * Each installed runtime has a private rootfs, so the guest /tmp stays inside
 * the app sandbox and follows the normal sticky-directory convention.
 */
#pragma once
#ifndef _PATH_TMP
#define _PATH_TMP "/tmp/"
#endif
