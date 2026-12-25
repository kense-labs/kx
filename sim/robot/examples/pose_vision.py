"""Find colored spherical fiducials in restricted KX RGB-D images."""

import math
from statistics import median

from motion_vision import sphere

# Each pixel stores range along a unit ray, not projective depth.
_F = math.tan(0.96 / 2)
_X = [(i - 63.5) * 1.6 * _F / 64 for i in range(128)]
_Y = [(i - 47.5) * _F / 48 for i in range(96)]
_RAYS = [(x, y, 1 / math.hypot(x, y, 1)) for y in _Y for x in _X]


def clouds(scan, wanted=None):
    if not isinstance(scan, dict) or tuple(scan.get(k) for k in ("width", "height", "fov_y", "aspect")) != (128,96,.96,1.6):
        raise ValueError("Expected a KX 128x96 depth image")
    rect = scan.get("crop", [0,0,128,96])
    if not isinstance(rect,list) or len(rect)!=4 or any(type(i) is not int for i in rect):
        raise ValueError("Invalid crop")
    x0,y0,w,h = rect
    if not (0<=x0<x0+w<=128 and 0<=y0<y0+h<=96):
        raise ValueError("Invalid crop")
    rgb, distances = scan.get("rgb"), scan.get("distances")
    if not all(isinstance(row,list) and len(row)==w*h for row in (rgb,distances)):
        raise ValueError("Missing RGB-D channels")
    groups = {}
    for i,c in enumerate(rgb):
        d=distances[i]
        if c is None and d is None:
            continue
        if type(c) is not int or not 0<=c<=0xffffff or type(d) not in (float,int) or not 0<=d<=1001:
            raise ValueError("Invalid RGB-D sample")
        if wanted is not None and c not in wanted:
            continue
        if not .6 < d < 3.6:
            continue
        x,y,scale = _RAYS[(y0+i//w)*128 + x0+i%w]
        depth = d*scale
        groups.setdefault(c,[]).append((depth*x,depth*y,depth))
    return groups


def solve(xx,xy,xz,yy,yz,zz,bx,by,bz):
    a,b,c = yy*zz-yz*yz, xz*yz-xy*zz, xy*yz-yy*xz
    d,e,f = xx*zz-xz*xz, xy*xz-xx*yz, xx*yy-xy*xy
    det = xx*a + xy*b + xz*c
    if det < .00075*(xx+yy+zz)**3 or det <= 0:
        raise ValueError("Insufficient angular span")
    return ((a*bx+b*by+c*bz)/det,(b*bx+d*by+e*bz)/det,(c*bx+e*by+f*bz)/det)


def fit(points, radius=None):
    """Initialize from a free sphere, then constrain the radius in noisy views."""
    if len(points)<7:
        raise ValueError("Insufficient samples")
    cx,cy,cz = sphere(points)
    clean = radius is None
    if clean:
        radius = median(math.dist(p,(cx,cy,cz)) for p in points)
    if not .055<=radius<=.12:
        raise ValueError("Unexpected sphere radius")
    # Range perturbations are radial along the viewing ray. At grazing
    # incidence they induce little normal error. Cap the resulting weights.
    r2=radius**2
    for _ in range(1 if clean else 5):
        xx=xy=xz=yy=yz=zz=bx=by=bz=0.
        for x,y,z in points:
            a,b,c = cx-x,cy-y,cz-z
            residual = .5*(r2-a*a-b*b-c*c)
            w = 1 if clean else 1 / max(.06,(a*x+b*y+c*z)**2 / (r2*(x*x+y*y+z*z)))
            xx+=w*a*a
            xy+=w*a*b
            xz+=w*a*c
            yy+=w*b*b
            yz+=w*b*c
            zz+=w*c*c
            bx+=w*a*residual
            by+=w*b*residual
            bz+=w*c*residual
        dx,dy,dz = solve(xx,xy,xz,yy,yz,zz,bx,by,bz)
        cx+=dx
        cy+=dy
        cz+=dz
        if dx*dx+dy*dy+dz*dz<1e-14:
            break
    if cz<=radius or not .8<math.hypot(cx,cy,cz)<3.35:
        raise ValueError("Unreachable sphere")
    square = 0.
    for x,y,z in points:
        a,b,c = cx-x,cy-y,cz-z
        error=math.hypot(a,b,c)-radius
        if abs(error) > (.00025 if clean else .0032) or a*x+b*y+c*z < -.004*cz:
            raise ValueError("Inconsistent visible hemisphere")
        square+=error**2
    if square > len(points)*(.00005 if clean else .0014)**2:
        raise ValueError("Surface is not spherical")
    return (cx,cy,cz),radius


def identify(views):
    """Collect unique spherical markers across clean images. Reject ambiguity."""
    if not isinstance(views,dict) or len(views)!=3:
        raise ValueError("Expected three reference views")
    found={}
    for scan in views.values():
        for color,points in clouds(scan).items():
            try:
                _, radius=fit(points)
            except ValueError:
                continue
            found.setdefault(color,[]).append(radius)
    if len(found)!=3 or any(max(v)-min(v)>.0005 for v in found.values()):
        raise ValueError("Expected exactly three consistent sphere colors")
    return {c:median(found[c]) for c in sorted(found)}


def observe(scan,radii):
    """Return only confidently measured centers, in right/down/forward metres."""
    if not isinstance(radii,dict) or len(radii)!=3 or any(
        type(c) is not int or not 0<=c<=0xffffff or type(r) not in (float,int) or not .055<=r<=.12
        for c,r in radii.items()
    ):
        raise ValueError("Invalid marker calibration")
    result={}
    for c,points in clouds(scan,radii).items():
        try:
            result[c]=fit(points,radii[c])[0]
        except ValueError:
            continue
    return result
