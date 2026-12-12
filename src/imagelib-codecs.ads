--  The decoders, one child per format, each giving its image at its own
--  size (an SVG at the size asked): Imagelib dispatches to them by Detect,
--  and fits what they give to the size its caller asked for.
private package Imagelib.Codecs is
end Imagelib.Codecs;
