local Image = {}

Image.MAX_SIZE = 8 * 1024 * 1024
Image.PNG_SIGNATURE = "\137PNG\r\n\26\n"

function Image.pngDimensions(data: string?, minimum: number, maximum: number)
  if
    not data
    or #data < 45
    or #data > Image.MAX_SIZE
    or data:sub(1, 8) ~= Image.PNG_SIGNATURE
    or data:sub(9, 16) ~= "\0\0\0\13IHDR"
    or data:sub(-12) ~= "\0\0\0\0IEND\174\66\96\130"
  then
    return nil
  end
  local width, height = string.unpack(">I4I4", data, 17)
  if width >= minimum and height >= minimum and width <= maximum and height <= maximum then
    return width, height
  end
  return nil
end

-- Return only entries whose payload fits entirely outside the ICO directory.
function Image.icoEntries(data: string?)
  local entries = {}
  if not data or #data < 22 or #data > Image.MAX_SIZE or data:sub(1, 4) ~= "\0\0\1\0" then
    return entries
  end
  local count = string.unpack("<I2", data, 5)
  local directoryEnd = 6 + count * 16
  if count > 256 or directoryEnd > #data then
    return entries
  end
  for index = 0, count - 1 do
    local width, height, bpp, length, offset = string.unpack("<BBxxxxI2I4I4", data, 7 + index * 16)
    if length > 0 and offset >= directoryEnd and offset + length <= #data then
      entries[#entries + 1] = {
        index = index,
        width = width == 0 and 256 or width,
        height = height == 0 and 256 or height,
        bpp = bpp,
        offset = offset,
        length = length,
      }
    end
  end
  return entries
end

return Image
