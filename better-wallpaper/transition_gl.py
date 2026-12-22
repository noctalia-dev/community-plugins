"""Execute Noctalia's upstream GLSL in a surfaceless OpenGL ES context."""
import ctypes as c
import json
from pathlib import Path

I, U, F, P, S = c.c_int, c.c_uint, c.c_float, c.c_void_p, c.c_char_p
EGL = c.CDLL("libEGL.so.1")
GL = c.CDLL("libGLESv2.so.2")


def bind(library, prefix, signatures):
    for name, signature in signatures.items():
        function = getattr(library, prefix + name)
        function.restype, *function.argtypes = signature
        setattr(library, name, function)


bind(EGL, "egl", {
    "GetPlatformDisplay": (P, U, P, P), "Initialize": (U, P, P, P),
    "BindAPI": (U, U), "ChooseConfig": (U, P, P, P, I, P),
    "CreatePbufferSurface": (P, P, P, P), "CreateContext": (P, P, P, P, P),
    "MakeCurrent": (U, P, P, P, P),
})
bind(GL, "gl", {
    "CreateShader": (U, U), "ShaderSource": (None, U, I, P, P), "CompileShader": (None, U),
    "GetShaderiv": (None, U, U, P), "GetShaderInfoLog": (None, U, I, P, P),
    "CreateProgram": (U,), "AttachShader": (None, U, U), "LinkProgram": (None, U),
    "GetProgramiv": (None, U, U, P), "GetProgramInfoLog": (None, U, I, P, P),
    "UseProgram": (None, U), "GetAttribLocation": (I, U, S), "GetUniformLocation": (I, U, S),
    "Uniform1i": (None, I, I), "Uniform1f": (None, I, F), "Uniform2f": (None, I, F, F),
    "Uniform4f": (None, I, F, F, F, F), "UniformMatrix3fv": (None, I, I, c.c_ubyte, P),
    "GenTextures": (None, I, P), "ActiveTexture": (None, U), "BindTexture": (None, U, U),
    "TexParameteri": (None, U, U, I), "TexImage2D": (None, U, I, I, I, I, I, U, U, P),
    "GenerateMipmap": (None, U), "Viewport": (None, I, I, I, I),
    "VertexAttribPointer": (None, U, I, U, c.c_ubyte, I, P), "EnableVertexAttribArray": (None, U),
    "DrawArrays": (None, U, I, I), "ReadPixels": (None, I, I, I, I, U, U, P),
    "GetIntegerv": (None, U, P), "GetError": (U,),
})


def ints(*values):
    return (I * len(values))(*values)


def check(condition, message):
    if not condition:
        raise RuntimeError(message)


def create_context(width, height):
    display = EGL.GetPlatformDisplay(0x31DD, None, None)  # EGL_PLATFORM_SURFACELESS_MESA
    check(display and EGL.Initialize(display, None, None), "Could not initialize surfaceless EGL")
    check(EGL.BindAPI(0x30A0), "Could not select OpenGL ES")
    config, count = P(), I()
    # Pbuffer, ES3, RGBA8888.
    attributes = ints(0x3033, 1, 0x3040, 0x40, 0x3024, 8, 0x3023, 8, 0x3022, 8, 0x3021, 8, 0x3038)
    check(EGL.ChooseConfig(display, attributes, c.byref(config), 1, c.byref(count)) and count.value,
          "No RGBA OpenGL ES config")
    surface = EGL.CreatePbufferSurface(display, config, ints(0x3057, width, 0x3056, height, 0x3038))
    context = EGL.CreateContext(display, config, None, ints(0x3098, 3, 0x3038))
    check(surface and context and EGL.MakeCurrent(display, surface, surface, context),
          "Could not create OpenGL ES renderer")


def compile_shader(kind, source):
    shader = GL.CreateShader(kind)
    data = S(source.encode())
    GL.ShaderSource(shader, 1, c.byref(data), None)
    GL.CompileShader(shader)
    status = I()
    GL.GetShaderiv(shader, 0x8B81, c.byref(status))
    if not status.value:
        log = c.create_string_buffer(4096)
        GL.GetShaderInfoLog(shader, len(log), None, log)
        raise RuntimeError(log.value.decode(errors="replace"))
    return shader


class Renderer:
    def __init__(self, width, height, effect, images, fill, geometry, parameters):
        self.width, self.height = width, height
        create_context(width, height)
        shaders = json.loads(Path(__file__).with_name("noctalia-v5.8-shaders.json").read_text())
        program = GL.CreateProgram()
        GL.AttachShader(program, compile_shader(0x8B31, shaders["vertex"]))
        GL.AttachShader(program, compile_shader(0x8B30, shaders["prefix"] + shaders["effects"][effect]))
        GL.LinkProgram(program)
        status = I()
        GL.GetProgramiv(program, 0x8B82, c.byref(status))
        if not status.value:
            log = c.create_string_buffer(4096)
            GL.GetProgramInfoLog(program, len(log), None, log)
            raise RuntimeError(log.value.decode(errors="replace"))
        GL.UseProgram(program)
        self.program = program
        self.progress = self.location("u_progress")
        self.quad = (F * 12)(0, 0, 1, 0, 0, 1, 0, 1, 1, 0, 1, 1)
        position = GL.GetAttribLocation(program, b"a_position")
        GL.VertexAttribPointer(position, 2, 0x1406, 0, 0, self.quad)
        GL.EnableVertexAttribArray(position)
        size = tuple(geometry["size"])
        self.set_uniform("u_surface_size", size)
        self.set_uniform("u_quad_size", size)
        # Flip the framebuffer, so glReadPixels emits top-to-bottom rows.
        matrix = (F * 9)(1, 0, 0, 0, -1, 0, 0, size[1], 1)
        GL.UniformMatrix3fv(self.location("u_transform"), 1, 0, matrix)
        fill_index = ("center", "crop", "fit", "stretch", "repeat", "span").index(geometry["mode"])
        x, y, w, h, left, top, total_w, total_h = geometry["bounds"]
        for name, value in {
            "fillMode": fill_index, "screenWidth": size[0], "screenHeight": size[1], "fillColor": fill,
            "spanOffset": (x - left, y - top), "spanMonitorSize": (w, h),
            "spanTotalSize": (total_w, total_h), **parameters,
        }.items():
            self.set_uniform("u_" + name, value)
        for slot, source in enumerate(images, 1):
            self.load_source(slot, source, fill_index == 4)
        GL.Viewport(0, 0, width, height)
        check(GL.GetError() == 0, "Could not configure wallpaper shader")

    def location(self, name):
        return GL.GetUniformLocation(self.program, name.encode())

    def set_uniform(self, name, value):
        loc = self.location(name)
        if isinstance(value, tuple):
            (GL.Uniform2f if len(value) == 2 else GL.Uniform4f)(loc, *value)
        else:
            GL.Uniform1f(loc, value)

    def load_source(self, slot, source, repeat):
        color = isinstance(source, tuple)
        GL.Uniform1i(self.location(f"u_source{slot}"), slot - 1)
        self.set_uniform(f"u_sourceKind{slot}", int(color))
        if color:
            self.set_uniform(f"u_sourceColor{slot}", source)
            return
        maximum = I()
        GL.GetIntegerv(0x0D33, c.byref(maximum))
        source.thumbnail((maximum.value, maximum.value))
        width, height = source.size
        texture = U()
        GL.GenTextures(1, c.byref(texture))
        GL.ActiveTexture(0x84C0 + slot - 1)
        GL.BindTexture(0x0DE1, texture)
        wrap = 0x2901 if repeat else 0x812F
        for key, value in ((0x2802, wrap), (0x2803, wrap), (0x2801, 0x2703), (0x2800, 0x2601)):
            GL.TexParameteri(0x0DE1, key, value)
        GL.TexImage2D(0x0DE1, 0, 0x1908, width, height, 0, 0x1908, 0x1401, source.tobytes())
        GL.GenerateMipmap(0x0DE1)
        self.set_uniform(f"u_imageWidth{slot}", width)
        self.set_uniform(f"u_imageHeight{slot}", height)

    def draw(self, progress, target):
        GL.Uniform1f(self.progress, progress)
        GL.DrawArrays(4, 0, 6)
        GL.ReadPixels(0, 0, self.width, self.height, 0x1908, 0x1401, target)
