{
  stdenv,
  vulkan-headers,
  vulkan-loader,
}:

stdenv.mkDerivation {
  pname = "coopmat-list";
  version = "0.1.0";
  src = ../src/coopmat-list;
  buildInputs = [
    vulkan-headers
    vulkan-loader
  ];
  buildPhase = ''
    $CC -O2 -std=c11 -Wall -Wextra -o coopmat-list coopmat-list.c -lvulkan
  '';
  installPhase = ''
    install -Dm755 coopmat-list $out/bin/coopmat-list
  '';
  meta.description = "List VK_KHR_cooperative_matrix shapes and types per Vulkan device, as JSON";
}
