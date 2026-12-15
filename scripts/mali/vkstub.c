/* Vulkan symbol stubs for the KWin process only.
 *
 * libhybris' libvulkan.so implements every vk* entry point as an IFUNC whose
 * resolver calls android_dlopen().  KWin/Qt are linked with BIND_NOW, so ld.so
 * executes those resolvers during relocation, before glibc has initialised its
 * thread pointer image.  dlsym() -> dlerror() -> malloc() then dereferences the
 * still-zero tcache TLS slot and crashes (glibc 2.43 __libc_malloc fast path).
 *
 * KWin never uses Vulkan (it renders through EGL/GLES via libhybris).  Defining
 * the referenced entry points in a preloaded DSO shadows the shim's IFUNCs, so
 * no resolver runs at startup.  Children do not inherit LD_PRELOAD (scrubenv.so
 * removes it), so real Vulkan applications still get the working hybris shim.
 */
#define STUB(name) long name(void) { return 0; }

/* libkwin */
STUB(vkGetPhysicalDeviceFormatProperties2)
STUB(vkGetPhysicalDeviceImageFormatProperties2)
STUB(vkGetPhysicalDeviceImageFormatProperties2KHR)

/* Qt Wayland/Vulkan */
STUB(vkAllocateMemory)
STUB(vkCreateBuffer)
STUB(vkCreateImage)
STUB(vkCreateInstance)
STUB(vkCreateSwapchainKHR)
STUB(vkCreateWaylandSurfaceKHR)
STUB(vkDestroySurfaceKHR)
STUB(vkEnumerateDeviceExtensionProperties)
STUB(vkEnumerateInstanceExtensionProperties)
STUB(vkFreeMemory)
STUB(vkGetMemoryFdKHR)
STUB(vkGetPhysicalDeviceExternalBufferProperties)
STUB(vkGetPhysicalDeviceExternalBufferPropertiesKHR)
STUB(vkGetPhysicalDeviceFeatures)
STUB(vkGetPhysicalDeviceFeatures2)
STUB(vkGetPhysicalDeviceFeatures2KHR)
STUB(vkGetPhysicalDeviceProperties)
STUB(vkGetPhysicalDeviceProperties2)
STUB(vkGetPhysicalDeviceSurfaceCapabilitiesKHR)
STUB(vkGetPhysicalDeviceWaylandPresentationSupportKHR)

/* Returns a function pointer; must be NULL rather than -1. */
void *vkGetInstanceProcAddr(void) { return 0; }
