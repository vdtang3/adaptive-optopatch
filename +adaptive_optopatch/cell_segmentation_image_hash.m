function hash = cell_segmentation_image_hash(image)
% SHA-256 of a snap image, as lowercase hex: the snap identity a segmentation
% is checked against.
%
%   hash = cell_segmentation_image_hash(snap.img)
%
% A snap's stem (HHMMSS_..._cam-<camera>) is its only name, and it can repeat
% across days or be reused when a file is replaced. The masks are only
% meaningful on the exact pixels they were drawn on, so a segmentation also
% records the hash of those pixels, and every reader compares it before use.
%
% Hashed: the class name, the size and the raw bytes in MATLAB's column-major
% order - "<class>;<rows>,<cols>;" followed by the bytes. The same definition
% is implemented in Luminos (src/Experimental_Scripts/Cell_Segmentation/
% cell_segmentation_image_hash.m); both test suites check the same vector.

arguments
    image {mustBeNumeric, mustBeReal}
end
header = uint8(sprintf('%s;%s;', class(image), strjoin(string(size(image)), ',')));
if isempty(image)
    bytes = uint8([]);
else
    bytes = typecast(reshape(image, [], 1), 'uint8');
end
digest = java.security.MessageDigest.getInstance('SHA-256');
digest.update(typecast(header(:), 'int8'));
if ~isempty(bytes)
    digest.update(typecast(bytes(:), 'int8'));
end
hash = string(sprintf('%02x', typecast(digest.digest(), 'uint8')));
end
