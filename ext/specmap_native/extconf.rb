# frozen_string_literal: true

require "mkmf"

SOURCE = File.read(File.join(__dir__, "specmap_native.c"))
EMPTY_MAKEFILE = "all:\n\t@:\ninstall:\n\t@:\nclean:\n\t@:\n"

def compiles?(source)
  try_compile(source)
rescue RuntimeError
  false
end

if compiles?(SOURCE)
  create_makefile("specmap_native")
else
  File.write("Makefile", EMPTY_MAKEFILE)
end
