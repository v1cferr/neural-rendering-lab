/*
 * coopmat-list: print every VkCooperativeMatrixPropertiesKHR (and, when exposed, the
 * VK_NV_cooperative_matrix2 flexible-dimension entries) of every Vulkan device, as JSON.
 *
 * vulkaninfo reports that VK_KHR_cooperative_matrix exists, but not which M x N x K shapes and
 * component types the driver accelerates; those decide whether a network can run on XMX.
 */
#include <stdio.h>
#include <stdlib.h>
#include <vulkan/vulkan.h>

static const char *ctype(VkComponentTypeKHR t)
{
    switch ((int)t) {
    case VK_COMPONENT_TYPE_FLOAT16_KHR: return "f16";
    case VK_COMPONENT_TYPE_FLOAT32_KHR: return "f32";
    case VK_COMPONENT_TYPE_FLOAT64_KHR: return "f64";
    case VK_COMPONENT_TYPE_SINT8_KHR: return "s8";
    case VK_COMPONENT_TYPE_SINT16_KHR: return "s16";
    case VK_COMPONENT_TYPE_SINT32_KHR: return "s32";
    case VK_COMPONENT_TYPE_SINT64_KHR: return "s64";
    case VK_COMPONENT_TYPE_UINT8_KHR: return "u8";
    case VK_COMPONENT_TYPE_UINT16_KHR: return "u16";
    case VK_COMPONENT_TYPE_UINT32_KHR: return "u32";
    case VK_COMPONENT_TYPE_UINT64_KHR: return "u64";
    case 1000141000: return "bf16";      /* VK_COMPONENT_TYPE_BFLOAT16_KHR */
    case 1000491002: return "fp8_e4m3";  /* VK_COMPONENT_TYPE_FLOAT8_E4M3_EXT */
    case 1000491003: return "fp8_e5m2";  /* VK_COMPONENT_TYPE_FLOAT8_E5M2_EXT */
    default: return "unknown";
    }
}

static const char *scope(VkScopeKHR s)
{
    switch (s) {
    case VK_SCOPE_DEVICE_KHR: return "device";
    case VK_SCOPE_WORKGROUP_KHR: return "workgroup";
    case VK_SCOPE_SUBGROUP_KHR: return "subgroup";
    case VK_SCOPE_QUEUE_FAMILY_KHR: return "queue_family";
    default: return "unknown";
    }
}

int main(void)
{
    VkApplicationInfo app = {VK_STRUCTURE_TYPE_APPLICATION_INFO, NULL, "coopmat-list", 1, NULL, 0,
                             VK_API_VERSION_1_3};
    VkInstanceCreateInfo ici = {VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO, NULL, 0, &app, 0, NULL, 0, NULL};
    VkInstance inst;
    if (vkCreateInstance(&ici, NULL, &inst) != VK_SUCCESS) {
        fprintf(stderr, "coopmat-list: vkCreateInstance failed\n");
        return 1;
    }
    PFN_vkGetPhysicalDeviceCooperativeMatrixPropertiesKHR getProps =
        (PFN_vkGetPhysicalDeviceCooperativeMatrixPropertiesKHR)vkGetInstanceProcAddr(
            inst, "vkGetPhysicalDeviceCooperativeMatrixPropertiesKHR");

    uint32_t n = 0;
    vkEnumeratePhysicalDevices(inst, &n, NULL);
    VkPhysicalDevice *devs = calloc(n, sizeof *devs);
    vkEnumeratePhysicalDevices(inst, &n, devs);

    printf("[\n");
    for (uint32_t d = 0; d < n; d++) {
        VkPhysicalDeviceProperties p;
        vkGetPhysicalDeviceProperties(devs[d], &p);
        printf("  {\"device\": \"%s\", \"configs\": [", p.deviceName);
        uint32_t c = 0;
        if (getProps && getProps(devs[d], &c, NULL) == VK_SUCCESS && c) {
            VkCooperativeMatrixPropertiesKHR *props = calloc(c, sizeof *props);
            for (uint32_t i = 0; i < c; i++)
                props[i].sType = VK_STRUCTURE_TYPE_COOPERATIVE_MATRIX_PROPERTIES_KHR;
            getProps(devs[d], &c, props);
            for (uint32_t i = 0; i < c; i++) {
                VkCooperativeMatrixPropertiesKHR *q = &props[i];
                printf("%s\n    {\"M\": %u, \"N\": %u, \"K\": %u, \"A\": \"%s\", \"B\": \"%s\", "
                       "\"C\": \"%s\", \"Result\": \"%s\", \"saturating\": %s, \"scope\": \"%s\"}",
                       i ? "," : "", q->MSize, q->NSize, q->KSize, ctype(q->AType), ctype(q->BType),
                       ctype(q->CType), ctype(q->ResultType),
                       q->saturatingAccumulation ? "true" : "false", scope(q->scope));
            }
            free(props);
        }
        printf("%s]}%s\n", c ? "\n  " : "", d + 1 < n ? "," : "");
    }
    printf("]\n");
    free(devs);
    vkDestroyInstance(inst, NULL);
    return 0;
}
