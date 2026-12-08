/*
 * Copyright 2026 VirtioVGA contributors
 * SPDX-License-Identifier: MIT
 *
 * Venus renderer backend for the VirtioVGA kext on macOS.
 * Based in part on vn_renderer_virtgpu.c and vn_renderer_vtest.c:
 * Copyright 2019 Google LLC
 */

#include "virtio/virtio-gpu/venus_hw.h"

#include <IOKit/IOKitLib.h>
#include <pthread.h>
#include <string.h>

#include "util/os_misc.h"
#include "util/os_time.h"
#include "util/u_dynarray.h"

#include "vn_renderer_internal.h"
#include "vv_render_api.h"

#define VVIDEO_PCI_VENDOR_ID 0x1af4
#define VVIDEO_PCI_DEVICE_ID 0x1050
#define VVIDEO_VENUS_CAPSET_ID 4
#define VVIDEO_MAX_CAPSET_SIZE 4096
#define VVIDEO_MAX_RINGS 64

#define VVIDEO_NS_PER_MS 1000000ull

/* Longest single wait in the kernel.  Waits are split so that a thread notices
 * device loss and syncs signaled by the CPU.
 */
#define VVIDEO_WAIT_SLICE_MS 100
/* The device checks fences every 10ms, so nothing is gained by being finer. */
#define VVIDEO_WAIT_ANY_SLICE_MS 10

/* When the worker process of a context dies on the host, virglrenderer returns
 * its pending fences as signaled after a delay.  A fence that took at least
 * this long is trusted only after the worker has answered on the CPU ring.
 */
#define VVIDEO_SUSPICIOUS_FENCE_MS 300
#define VVIDEO_PROBE_MS 3000
/* The CPU ring is signaled as soon as the renderer has consumed a submission.
 * The bound is generous because ring destruction joins a host thread that may
 * be compiling pipelines.
 */
#define VVIDEO_CPU_RING_TIMEOUT_MS 30000

struct vvideo_point {
   uint64_t value;
   uint64_t seqno;
   int64_t submit_time;
   uint32_t ring_idx;
};

struct vvideo_sync {
   struct vn_renderer_sync base;

   /* protected by vvideo::sync_mutex */
   uint64_t value;
   struct util_dynarray points;
};

struct vvideo_shmem {
   struct vn_renderer_shmem base;
   uint64_t handle;
};

struct vvideo_bo {
   struct vn_renderer_bo base;
   uint64_t handle;
   bool mappable;
};

struct vvideo {
   struct vn_renderer base;

   struct vn_instance *instance;

   io_connect_t connection;
   VVRenderDeviceInfo device;
   struct virgl_renderer_capset_venus capset;

   /* sync state: values, pending points, completed seqnos and loss */
   bool sync_initialized;
   pthread_mutex_t sync_mutex;
   pthread_cond_t sync_cond;
   uint64_t completed[VVIDEO_MAX_RINGS];
   bool lost;

   struct vn_renderer_shmem_cache shmem_cache;
};

static inline struct vvideo *
to_vvideo(struct vn_renderer *renderer)
{
   return (struct vvideo *)renderer;
}

static kern_return_t
vvideo_call(struct vvideo *vv,
            uint32_t selector,
            const uint64_t *in,
            uint32_t in_count,
            uint64_t *out,
            uint32_t out_count)
{
   return IOConnectCallMethod(vv->connection, selector, in, in_count, NULL, 0,
                              out, out_count ? &out_count : NULL, NULL, NULL);
}

static kern_return_t
vvideo_call_submit(struct vvideo *vv,
                   uint32_t ring_idx,
                   const void *cs_data,
                   size_t cs_size,
                   uint64_t *out_seqno)
{
   const uint64_t in = ring_idx;
   uint32_t out_count = 1;
   return IOConnectCallMethod(vv->connection, kVVRenderSubmit, &in, 1,
                              cs_size ? cs_data : NULL, cs_size, out_seqno,
                              &out_count, NULL, NULL);
}

static kern_return_t
vvideo_call_wait(struct vvideo *vv,
                 uint32_t ring_idx,
                 uint64_t seqno,
                 uint32_t timeout_ms)
{
   const uint64_t in[] = { ring_idx, seqno, timeout_ms };
   return vvideo_call(vv, kVVRenderWait, in, ARRAY_SIZE(in), NULL, 0);
}

static void
vvideo_set_lost_locked(struct vvideo *vv, const char *reason)
{
   if (!vv->lost)
      vn_log(vv->instance, "device lost: %s", reason);
   vv->lost = true;
   pthread_cond_broadcast(&vv->sync_cond);
}

static void
vvideo_set_lost(struct vvideo *vv, const char *reason)
{
   pthread_mutex_lock(&vv->sync_mutex);
   vvideo_set_lost_locked(vv, reason);
   pthread_mutex_unlock(&vv->sync_mutex);
}

static bool
vvideo_is_lost(struct vvideo *vv)
{
   pthread_mutex_lock(&vv->sync_mutex);
   const bool lost = vv->lost;
   pthread_mutex_unlock(&vv->sync_mutex);
   return lost;
}

/* Returns false when the device is lost. */
static bool
vvideo_probe_worker(struct vvideo *vv)
{
   const int64_t deadline =
      os_time_get_nano() + VVIDEO_PROBE_MS * VVIDEO_NS_PER_MS;

   uint64_t seqno;
   kern_return_t kr;
   do {
      kr = vvideo_call_submit(vv, 0, NULL, 0, &seqno);
   } while (kr == kIOReturnBusy && os_time_get_nano() < deadline);
   /* other threads keep the submission slots busy, which says nothing */
   if (kr == kIOReturnBusy)
      return true;

   while (kr == kIOReturnSuccess) {
      kr = vvideo_call_wait(vv, 0, seqno, VVIDEO_WAIT_SLICE_MS);
      if (kr == kIOReturnSuccess)
         return true;
      if (kr != kIOReturnTimeout || os_time_get_nano() >= deadline)
         break;
      kr = kIOReturnSuccess;
   }

   vvideo_set_lost(vv, "no answer from the host worker");
   return false;
}

/* Waits for a seqno without holding sync_mutex.  Returns VK_SUCCESS,
 * VK_TIMEOUT or VK_ERROR_DEVICE_LOST.
 */
static VkResult
vvideo_wait_point(struct vvideo *vv,
                  const struct vvideo_point *point,
                  uint32_t timeout_ms)
{
   const kern_return_t kr =
      vvideo_call_wait(vv, point->ring_idx, point->seqno, timeout_ms);
   const int64_t elapsed = os_time_get_nano() - point->submit_time;

   if (kr == kIOReturnTimeout) {
      if (point->ring_idx == 0 &&
          elapsed >
             (int64_t)(VVIDEO_CPU_RING_TIMEOUT_MS * VVIDEO_NS_PER_MS)) {
         vvideo_set_lost(vv, "CPU ring timed out");
         return VK_ERROR_DEVICE_LOST;
      }
      return VK_TIMEOUT;
   }

   if (kr != kIOReturnSuccess) {
      vvideo_set_lost(vv, "wait failed");
      return VK_ERROR_DEVICE_LOST;
   }

   if (point->ring_idx != 0 &&
       elapsed > (int64_t)(VVIDEO_SUSPICIOUS_FENCE_MS * VVIDEO_NS_PER_MS) &&
       !vvideo_probe_worker(vv))
      return VK_ERROR_DEVICE_LOST;

   pthread_mutex_lock(&vv->sync_mutex);
   vv->completed[point->ring_idx] =
      MAX2(vv->completed[point->ring_idx], point->seqno);
   const bool lost = vv->lost;
   pthread_mutex_unlock(&vv->sync_mutex);

   return lost ? VK_ERROR_DEVICE_LOST : VK_SUCCESS;
}

/* Moves completed points into the value. */
static void
vvideo_sync_update_locked(struct vvideo *vv, struct vvideo_sync *sync)
{
   struct vvideo_point *points = util_dynarray_begin(&sync->points);
   const uint32_t count =
      util_dynarray_num_elements(&sync->points, struct vvideo_point);

   uint32_t kept = 0;
   for (uint32_t i = 0; i < count; i++) {
      if (vv->completed[points[i].ring_idx] >= points[i].seqno)
         sync->value = MAX2(sync->value, points[i].value);
      else
         points[kept++] = points[i];
   }
   sync->points.size = kept * sizeof(struct vvideo_point);
}

/* Returns the pending point that brings the sync to the value, if any. */
static bool
vvideo_sync_find_locked(const struct vvideo_sync *sync,
                        uint64_t value,
                        struct vvideo_point *out_point)
{
   /* not util_dynarray_foreach, which adds an offset to NULL when empty */
   const struct vvideo_point *points = util_dynarray_begin(&sync->points);
   const uint32_t count =
      util_dynarray_num_elements(&sync->points, struct vvideo_point);
   for (uint32_t i = 0; i < count; i++) {
      if (points[i].value >= value) {
         *out_point = points[i];
         return true;
      }
   }
   return false;
}

static VkResult
vvideo_sync_create(struct vn_renderer *renderer,
                   uint64_t initial_val,
                   struct vn_renderer_sync **out_sync)
{
   struct vvideo_sync *sync = calloc(1, sizeof(*sync));
   if (!sync)
      return VK_ERROR_OUT_OF_HOST_MEMORY;

   sync->value = initial_val;
   sync->points = UTIL_DYNARRAY_INIT;

   *out_sync = &sync->base;
   return VK_SUCCESS;
}

static void
vvideo_sync_destroy(struct vn_renderer *renderer,
                    struct vn_renderer_sync *_sync)
{
   struct vvideo_sync *sync = (struct vvideo_sync *)_sync;

   util_dynarray_fini(&sync->points);
   free(sync);
}

static VkResult
vvideo_sync_reset(struct vn_renderer *renderer,
                  struct vn_renderer_sync *_sync)
{
   struct vvideo *vv = to_vvideo(renderer);
   struct vvideo_sync *sync = (struct vvideo_sync *)_sync;

   pthread_mutex_lock(&vv->sync_mutex);
   sync->value = 0;
   util_dynarray_clear(&sync->points);
   pthread_mutex_unlock(&vv->sync_mutex);

   return VK_SUCCESS;
}

static VkResult
vvideo_sync_read(struct vn_renderer *renderer,
                 struct vn_renderer_sync *_sync,
                 uint64_t *val)
{
   struct vvideo *vv = to_vvideo(renderer);
   struct vvideo_sync *sync = (struct vvideo_sync *)_sync;

   while (true) {
      struct vvideo_point point;

      pthread_mutex_lock(&vv->sync_mutex);
      vvideo_sync_update_locked(vv, sync);
      *val = sync->value;
      const bool lost = vv->lost;
      const bool pending = vvideo_sync_find_locked(sync, 0, &point);
      pthread_mutex_unlock(&vv->sync_mutex);

      if (lost)
         return VK_ERROR_DEVICE_LOST;
      if (!pending)
         return VK_SUCCESS;

      /* points are in submission order, so stop at the first pending one */
      const VkResult result = vvideo_wait_point(vv, &point, 0);
      if (result == VK_TIMEOUT)
         return VK_SUCCESS;
      if (result != VK_SUCCESS)
         return result;
   }
}

static VkResult
vvideo_sync_write(struct vn_renderer *renderer,
                  struct vn_renderer_sync *_sync,
                  uint64_t val)
{
   struct vvideo *vv = to_vvideo(renderer);
   struct vvideo_sync *sync = (struct vvideo_sync *)_sync;

   pthread_mutex_lock(&vv->sync_mutex);
   sync->value = MAX2(sync->value, val);
   pthread_cond_broadcast(&vv->sync_cond);
   pthread_mutex_unlock(&vv->sync_mutex);

   return VK_SUCCESS;
}

static VkResult
vvideo_submit(struct vn_renderer *renderer,
              const struct vn_renderer_submit_batch *batch)
{
   struct vvideo *vv = to_vvideo(renderer);

   if (batch->cs_size > vv->device.maxSubmitBytes ||
       batch->ring_idx >= vv->device.ringCount) {
      vn_log(vv->instance, "submit too large: size %zu ring %u",
             batch->cs_size, batch->ring_idx);
      vvideo_set_lost(vv, "unsupported submission");
      return VK_ERROR_DEVICE_LOST;
   }

   /* reserve before submitting so that points can never be dropped */
   pthread_mutex_lock(&vv->sync_mutex);
   bool reserved = !vv->lost;
   for (uint32_t i = 0; reserved && i < batch->sync_count; i++) {
      struct vvideo_sync *sync = (struct vvideo_sync *)batch->syncs[i];
      vvideo_sync_update_locked(vv, sync);
      reserved = util_dynarray_ensure_cap(
         &sync->points, sync->points.size + sizeof(struct vvideo_point));
   }
   const bool lost = vv->lost;
   pthread_mutex_unlock(&vv->sync_mutex);
   if (!reserved)
      return lost ? VK_ERROR_DEVICE_LOST : VK_ERROR_OUT_OF_HOST_MEMORY;

   uint64_t seqno;
   kern_return_t kr;
   /* busy means that all submission slots are in use or a signal arrived */
   do {
      kr = vvideo_call_submit(vv, batch->ring_idx, batch->cs_data,
                              batch->cs_size, &seqno);
   } while (kr == kIOReturnBusy && !vvideo_is_lost(vv));

   if (kr != kIOReturnSuccess) {
      vn_log(vv->instance, "submit failed: 0x%x", kr);
      vvideo_set_lost(vv, "submit failed");
      return VK_ERROR_DEVICE_LOST;
   }

   if (!batch->sync_count)
      return VK_SUCCESS;

   const int64_t now = os_time_get_nano();
   pthread_mutex_lock(&vv->sync_mutex);
   for (uint32_t i = 0; i < batch->sync_count; i++) {
      struct vvideo_sync *sync = (struct vvideo_sync *)batch->syncs[i];
      const struct vvideo_point point = {
         .value = batch->sync_values[i],
         .seqno = seqno,
         .submit_time = now,
         .ring_idx = batch->ring_idx,
      };
      util_dynarray_append_typed(&sync->points, struct vvideo_point, point);
   }
   pthread_cond_broadcast(&vv->sync_cond);
   pthread_mutex_unlock(&vv->sync_mutex);

   return VK_SUCCESS;
}

static VkResult
vvideo_wait(struct vn_renderer *renderer, const struct vn_renderer_wait *wait)
{
   struct vvideo *vv = to_vvideo(renderer);
   const uint64_t deadline = os_time_get_absolute_timeout(wait->timeout);
   const uint32_t slice_ms = wait->wait_any && wait->sync_count > 1
                                ? VVIDEO_WAIT_ANY_SLICE_MS
                                : VVIDEO_WAIT_SLICE_MS;
   uint32_t next = 0;

   while (true) {
      struct vvideo_point point;
      bool pending = false;
      uint32_t reached = 0;

      pthread_mutex_lock(&vv->sync_mutex);
      if (vv->lost) {
         pthread_mutex_unlock(&vv->sync_mutex);
         return VK_ERROR_DEVICE_LOST;
      }

      /* Rotate the first sync so that wait_any looks at each pending point in
       * turn: only one of them can be waited on in the kernel at a time.
       */
      for (uint32_t n = 0; n < wait->sync_count; n++) {
         const uint32_t i = (next + n) % wait->sync_count;
         struct vvideo_sync *sync = (struct vvideo_sync *)wait->syncs[i];

         vvideo_sync_update_locked(vv, sync);
         if (sync->value >= wait->sync_values[i]) {
            reached++;
         } else if (!pending &&
                    vvideo_sync_find_locked(sync, wait->sync_values[i],
                                            &point)) {
            pending = true;
         }
      }

      if (reached == wait->sync_count || (wait->wait_any && reached)) {
         pthread_mutex_unlock(&vv->sync_mutex);
         return VK_SUCCESS;
      }

      const uint64_t now = os_time_get_nano();
      const bool expired = deadline != OS_TIMEOUT_INFINITE && now >= deadline;
      const uint64_t left = expired                           ? 0
                            : deadline == OS_TIMEOUT_INFINITE ? UINT64_MAX
                                                              : deadline - now;
      if (!pending) {
         /* nothing is submitted yet: wait for a submission or a CPU signal */
         if (expired) {
            pthread_mutex_unlock(&vv->sync_mutex);
            return VK_TIMEOUT;
         }
         const uint64_t ns =
            MIN2(left, VVIDEO_WAIT_SLICE_MS * VVIDEO_NS_PER_MS);
         const struct timespec ts = {
            .tv_sec = ns / 1000000000ull,
            .tv_nsec = ns % 1000000000ull,
         };
         pthread_cond_timedwait_relative_np(&vv->sync_cond, &vv->sync_mutex,
                                            &ts);
         pthread_mutex_unlock(&vv->sync_mutex);
         continue;
      }
      pthread_mutex_unlock(&vv->sync_mutex);

      /* round up so that a short timeout is not turned into a busy loop */
      const uint64_t left_ms = left / VVIDEO_NS_PER_MS +
                               (left % VVIDEO_NS_PER_MS ? 1 : 0);
      const VkResult result =
         vvideo_wait_point(vv, &point, MIN2(left_ms, slice_ms));
      if (result != VK_SUCCESS && result != VK_TIMEOUT)
         return result;
      if (result == VK_TIMEOUT && expired) {
         /* give every sync of wait_any one look even with a zero timeout */
         if (!wait->wait_any || ++next >= wait->sync_count)
            return VK_TIMEOUT;
         continue;
      }
      if (result == VK_TIMEOUT)
         next = (next + 1) % wait->sync_count;
   }
}

/* returns 0 on failure */
static uint32_t
vvideo_blob_create(struct vvideo *vv,
                   uint32_t blob_flags,
                   uint64_t size,
                   uint64_t blob_id,
                   uint64_t *out_handle)
{
   const uint64_t in[] = { kVVRenderBlobHost3d, blob_flags, size, blob_id };
   uint64_t out[2] = { 0 };
   const kern_return_t kr = vvideo_call(vv, kVVRenderAllocBlob, in,
                                        ARRAY_SIZE(in), out, ARRAY_SIZE(out));
   if (kr != kIOReturnSuccess) {
      vn_log(vv->instance, "failed to create blob of size %" PRIu64 ": 0x%x",
             size, kr);
      if (kr == kIOReturnAborted)
         vvideo_set_lost(vv, "blob creation aborted");
      return 0;
   }

   *out_handle = out[0];
   return out[1];
}

static void
vvideo_blob_free(struct vvideo *vv, uint64_t handle)
{
   const kern_return_t kr =
      vvideo_call(vv, kVVRenderFreeBlob, &handle, 1, NULL, 0);
   if (kr != kIOReturnSuccess)
      vn_log(vv->instance, "failed to free blob: 0x%x", kr);
}

static void *
vvideo_blob_map(struct vvideo *vv, uint64_t handle, uint64_t size)
{
   uint64_t out[3] = { 0 };
   const kern_return_t kr = vvideo_call(vv, kVVRenderMapBlob, &handle, 1, out,
                                        ARRAY_SIZE(out));
   if (kr != kIOReturnSuccess || out[1] < size) {
      vn_log(vv->instance, "failed to map blob of size %" PRIu64 ": 0x%x",
             size, kr);
      return NULL;
   }

   return (void *)(uintptr_t)out[0];
}

static VkResult
vvideo_bo_create_from_device_memory(
   struct vn_renderer *renderer,
   struct vn_renderer_submit_batch *batch,
   VkDeviceSize size,
   vn_object_id mem_id,
   VkMemoryPropertyFlags flags,
   VkExternalMemoryHandleTypeFlags external_handles,
   struct vn_renderer_bo **out_bo)
{
   struct vvideo *vv = to_vvideo(renderer);

   /* external memory is not advertised, see vvideo_init_renderer_info */
   assert(!external_handles);

   if (batch) {
      const VkResult result = vvideo_submit(renderer, batch);
      if (result != VK_SUCCESS)
         return result;
   }

   struct vvideo_bo *bo = calloc(1, sizeof(*bo));
   if (!bo)
      return VK_ERROR_OUT_OF_HOST_MEMORY;

   const bool mappable = flags & VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT;
   size = align64(size, vv->device.pageBytes);

   uint64_t handle;
   const uint32_t res_id = vvideo_blob_create(
      vv, mappable ? kVVRenderBlobMappable : 0, size, mem_id, &handle);
   if (!res_id) {
      free(bo);
      return VK_ERROR_OUT_OF_DEVICE_MEMORY;
   }

   *bo = (struct vvideo_bo){
      .base = {
         .refcount = VN_REFCOUNT_INIT(1),
         .res_id = res_id,
         .mmap_size = size,
      },
      .handle = handle,
      .mappable = mappable,
   };

   *out_bo = &bo->base;
   return VK_SUCCESS;
}

static bool
vvideo_bo_destroy(struct vn_renderer *renderer, struct vn_renderer_bo *_bo)
{
   struct vvideo_bo *bo = (struct vvideo_bo *)_bo;

   /* this also removes the mapping */
   vvideo_blob_free(to_vvideo(renderer), bo->handle);
   free(bo);
   return true;
}

static void *
vvideo_bo_map(struct vn_renderer *renderer,
              struct vn_renderer_bo *_bo,
              void *placed_addr)
{
   struct vvideo_bo *bo = (struct vvideo_bo *)_bo;

   /* VK_EXT_map_memory_placed is not advertised */
   if (placed_addr || !bo->mappable)
      return NULL;

   /* not thread-safe but is fine */
   if (!bo->base.mmap_ptr) {
      bo->base.mmap_ptr = vvideo_blob_map(to_vvideo(renderer), bo->handle,
                                          bo->base.mmap_size);
   }

   return bo->base.mmap_ptr;
}

static void
vvideo_bo_flush(struct vn_renderer *renderer,
                struct vn_renderer_bo *bo,
                VkDeviceSize offset,
                VkDeviceSize size)
{
   /* Mappings are write-combining.  All host-visible types are reported as
    * coherent, and the ring drains the buffers before each submission.
    */
}

static void
vvideo_bo_invalidate(struct vn_renderer *renderer,
                     struct vn_renderer_bo *bo,
                     VkDeviceSize offset,
                     VkDeviceSize size)
{
   /* nop: reads are never cached */
}

static int
vvideo_bo_export(struct vn_renderer *renderer, struct vn_renderer_bo *bo)
{
   return -1;
}

static void
vvideo_shmem_destroy_now(struct vn_renderer *renderer,
                         struct vn_renderer_shmem *_shmem)
{
   struct vvideo_shmem *shmem = (struct vvideo_shmem *)_shmem;

   vvideo_blob_free(to_vvideo(renderer), shmem->handle);
   free(shmem);
}

static void
vvideo_shmem_destroy(struct vn_renderer *renderer,
                     struct vn_renderer_shmem *shmem)
{
   if (vn_renderer_shmem_cache_add(&to_vvideo(renderer)->shmem_cache, shmem))
      return;

   vvideo_shmem_destroy_now(renderer, shmem);
}

static struct vn_renderer_shmem *
vvideo_shmem_create(struct vn_renderer *renderer, size_t size)
{
   struct vvideo *vv = to_vvideo(renderer);
   size = align64(size, vv->device.pageBytes);

   struct vn_renderer_shmem *cached_shmem =
      vn_renderer_shmem_cache_get(&vv->shmem_cache, size);
   if (cached_shmem) {
      cached_shmem->refcount = VN_REFCOUNT_INIT(1);
      return cached_shmem;
   }

   struct vvideo_shmem *shmem = calloc(1, sizeof(*shmem));
   if (!shmem)
      return NULL;

   uint64_t handle;
   const uint32_t res_id =
      vvideo_blob_create(vv, kVVRenderBlobMappable, size, 0, &handle);
   if (!res_id) {
      free(shmem);
      return NULL;
   }

   void *ptr = vvideo_blob_map(vv, handle, size);
   if (!ptr) {
      vvideo_blob_free(vv, handle);
      free(shmem);
      return NULL;
   }

   *shmem = (struct vvideo_shmem){
      .base = {
         .refcount = VN_REFCOUNT_INIT(1),
         .res_id = res_id,
         .mmap_size = size,
         .mmap_ptr = ptr,
      },
      .handle = handle,
   };

   return &shmem->base;
}

static void
vvideo_init_renderer_info(struct vvideo *vv)
{
   struct vn_renderer_info *info = &vv->base.info;

   info->pci.vendor_id = VVIDEO_PCI_VENDOR_ID;
   info->pci.device_id = VVIDEO_PCI_DEVICE_ID;

   info->has_dma_buf_import = false;
   info->has_external_sync = false;
   info->has_timeline_sync = !VN_PERF(NO_TIMELINE_SYNC);
   info->has_implicit_fencing = false;
   info->no_external_memory = true;
   info->no_host_cached = true;

   const struct virgl_renderer_capset_venus *capset = &vv->capset;
   info->wire_format_version = capset->wire_format_version;
   info->vk_xml_version = capset->vk_xml_version;
   info->vk_ext_command_serialization_spec_version =
      capset->vk_ext_command_serialization_spec_version;
   info->vk_mesa_venus_protocol_spec_version =
      capset->vk_mesa_venus_protocol_spec_version;

   /* ensure vk_extension_mask is large enough to hold all capset masks */
   STATIC_ASSERT(sizeof(info->vk_extension_mask) >=
                 sizeof(capset->vk_extension_mask1));
   memcpy(info->vk_extension_mask, capset->vk_extension_mask1,
          sizeof(capset->vk_extension_mask1));

   info->max_timeline_count = vv->device.ringCount;
   info->has_guest_vram = capset->use_guest_vram;
}

static void
vvideo_destroy(struct vn_renderer *renderer,
               const VkAllocationCallbacks *alloc)
{
   struct vvideo *vv = to_vvideo(renderer);

   vn_renderer_shmem_cache_fini(&vv->shmem_cache);

   if (vv->connection != IO_OBJECT_NULL)
      IOServiceClose(vv->connection);

   if (vv->sync_initialized) {
      pthread_cond_destroy(&vv->sync_cond);
      pthread_mutex_destroy(&vv->sync_mutex);
   }

   vk_free(alloc, vv);
}

static VkResult
vvideo_init_capset(struct vvideo *vv)
{
   uint8_t data[VVIDEO_MAX_CAPSET_SIZE] = { 0 };
   size_t size = vv->device.capsetBytes;
   if (!size || size > sizeof(data))
      return VK_ERROR_INITIALIZATION_FAILED;

   const uint64_t in[] = { vv->device.capsetId, vv->device.capsetVersion };
   const kern_return_t kr = IOConnectCallMethod(
      vv->connection, kVVRenderReadCapset, in, ARRAY_SIZE(in), NULL, 0, NULL,
      NULL, data, &size);
   if (kr != kIOReturnSuccess) {
      vn_log(vv->instance, "failed to read the capset: 0x%x", kr);
      return VK_ERROR_INITIALIZATION_FAILED;
   }

   /* fields that the host does not know stay zero */
   memcpy(&vv->capset, data, MIN2(size, sizeof(vv->capset)));

   if (!vv->capset.supports_blob_id_0 || !vv->capset.allow_vk_wait_syncs ||
       !vv->capset.supports_multiple_timelines) {
      vn_log(vv->instance, "the host renderer is too old");
      return VK_ERROR_INITIALIZATION_FAILED;
   }

   return VK_SUCCESS;
}

static VkResult
vvideo_open(struct vvideo *vv)
{
   /* VN_VVIDEO_SERVICE=accelerator면 같은 Venus 연결을 Metal 가속기 서비스로 연다(WI-14.008). WindowServer 샌드박스가
    * VirtioGpuRender의 user client를 막기 때문이다. 이 값은 WindowServer로 허용된 Metal 번들만 넣는다. 기본은 그대로. */
   const char *choice = os_get_option("VN_VVIDEO_SERVICE");
   const bool accelerator = choice != NULL && strcmp(choice, "accelerator") == 0;
   const char *service_class =
      accelerator ? kVVRenderAcceleratorServiceClass : kVVRenderServiceClass;
   const uint32_t connection_type =
      accelerator ? kVVRenderAcceleratorConnectionType : kVVRenderConnectionType;

   io_service_t service = IOServiceGetMatchingService(
      kIOMainPortDefault, IOServiceMatching(service_class));
   if (service == IO_OBJECT_NULL) {
      if (VN_DEBUG(INIT))
         vn_log(vv->instance, "no %s service", service_class);
      return VK_ERROR_INITIALIZATION_FAILED;
   }

   kern_return_t kr = IOServiceOpen(service, mach_task_self(),
                                    connection_type, &vv->connection);
   IOObjectRelease(service);
   if (kr != kIOReturnSuccess) {
      vv->connection = IO_OBJECT_NULL;
      vn_log(vv->instance, "failed to open the service: 0x%x", kr);
      return VK_ERROR_INITIALIZATION_FAILED;
   }

   size_t size = sizeof(vv->device);
   kr = IOConnectCallMethod(vv->connection, kVVRenderQueryDevice, NULL, 0,
                            NULL, 0, NULL, NULL, &vv->device, &size);
   if (kr != kIOReturnSuccess || size != sizeof(vv->device) ||
       vv->device.apiVersion != kVVRenderApiVersion ||
       vv->device.capsetId != VVIDEO_VENUS_CAPSET_ID ||
       !vv->device.ringCount || vv->device.ringCount > VVIDEO_MAX_RINGS ||
       !util_is_power_of_two_nonzero(vv->device.pageBytes)) {
      vn_log(vv->instance, "unsupported driver interface: 0x%x version %u",
             kr, vv->device.apiVersion);
      return VK_ERROR_INITIALIZATION_FAILED;
   }

   return VK_SUCCESS;
}

static VkResult
vvideo_init(struct vvideo *vv)
{
   if (pthread_mutex_init(&vv->sync_mutex, NULL))
      return VK_ERROR_OUT_OF_HOST_MEMORY;
   if (pthread_cond_init(&vv->sync_cond, NULL)) {
      pthread_mutex_destroy(&vv->sync_mutex);
      return VK_ERROR_OUT_OF_HOST_MEMORY;
   }
   vv->sync_initialized = true;

   VkResult result = vvideo_open(vv);
   if (result == VK_SUCCESS)
      result = vvideo_init_capset(vv);
   if (result != VK_SUCCESS)
      return result;

   const uint64_t capset_id = vv->device.capsetId;
   const kern_return_t kr =
      vvideo_call(vv, kVVRenderOpenContext, &capset_id, 1, NULL, 0);
   if (kr != kIOReturnSuccess) {
      vn_log(vv->instance, "failed to create a context: 0x%x", kr);
      return VK_ERROR_INITIALIZATION_FAILED;
   }

   vn_renderer_shmem_cache_init(&vv->shmem_cache, &vv->base,
                                vvideo_shmem_destroy_now);

   vvideo_init_renderer_info(vv);

   vv->base.ops.destroy = vvideo_destroy;
   vv->base.ops.submit = vvideo_submit;
   vv->base.ops.wait = vvideo_wait;

   vv->base.shmem_ops.create = vvideo_shmem_create;
   vv->base.shmem_ops.destroy = vvideo_shmem_destroy;

   vv->base.bo_ops.create_from_device_memory =
      vvideo_bo_create_from_device_memory;
   vv->base.bo_ops.create_from_dma_buf = NULL;
   vv->base.bo_ops.destroy = vvideo_bo_destroy;
   vv->base.bo_ops.export_dma_buf = vvideo_bo_export;
   vv->base.bo_ops.export_sync_file = vvideo_bo_export;
   vv->base.bo_ops.map = vvideo_bo_map;
   vv->base.bo_ops.flush = vvideo_bo_flush;
   vv->base.bo_ops.invalidate = vvideo_bo_invalidate;

   vv->base.sync_ops.create = vvideo_sync_create;
   vv->base.sync_ops.create_from_syncobj = NULL;
   vv->base.sync_ops.destroy = vvideo_sync_destroy;
   vv->base.sync_ops.export_syncobj = NULL;
   vv->base.sync_ops.reset = vvideo_sync_reset;
   vv->base.sync_ops.read = vvideo_sync_read;
   vv->base.sync_ops.write = vvideo_sync_write;

   return VK_SUCCESS;
}

VkResult
vn_renderer_create_vvideo(struct vn_instance *instance,
                          const VkAllocationCallbacks *alloc,
                          struct vn_renderer **renderer)
{
   struct vvideo *vv = vk_zalloc(alloc, sizeof(*vv), VN_DEFAULT_ALIGN,
                                 VK_SYSTEM_ALLOCATION_SCOPE_INSTANCE);
   if (!vv)
      return VK_ERROR_OUT_OF_HOST_MEMORY;

   vv->instance = instance;

   const VkResult result = vvideo_init(vv);
   if (result != VK_SUCCESS) {
      vvideo_destroy(&vv->base, alloc);
      return result;
   }

   *renderer = &vv->base;

   if (VN_DEBUG(INIT))
      vn_log(instance, "vvideo backend initialized");

   return VK_SUCCESS;
}
