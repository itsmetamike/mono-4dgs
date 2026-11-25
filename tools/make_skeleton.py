"""make_skeleton.py <4danyone_root> <views_dir> <frameset>

Writes frameset/skeleton.npz so SplatKit's trainer can advect: before each warm frame it carries the previous splat
along with the body, so training starts from the right pose. The pose is 4DAnyone's own body fit (GVHMR -> MHR70
keypoints, the same pose the views were generated from), in the format export_splat_frameset.py's write_skeleton()
uses: keypoints [frames, 70, 3] in the exported cameras' nerfstudio Z-up world.
"""
import sys
from pathlib import Path

import numpy as np

FDA, VIEWS, FS = Path(sys.argv[1]).resolve(), Path(sys.argv[2]), Path(sys.argv[3])
sys.path.insert(0, str(FDA))
from fdanyone.assets import resolve_regressor  # noqa: E402
from fdanyone.motion.result import MotionResult  # noqa: E402
from fdanyone.nerfstudio.cameras import _Y_UP_TO_Z_UP  # noqa: E402
from fdanyone.skeleton.keypoints import KEYPOINT_NAMES  # noqa: E402
from fdanyone.skeleton.pipeline import _body_geometry  # noqa: E402

geo = _body_geometry(MotionResult.load(VIEWS / "gvhmr"), resolve_regressor(None, model_dir=str(FDA / "models")),
                     FDA / "third_party/GVHMR", "cuda")
k = np.asarray(geo.keypoints_world, dtype=np.float64) @ np.asarray(_Y_UP_TO_Z_UP, dtype=np.float64)[:3, :3].T
np.savez(FS / "skeleton.npz", keypoints=k.astype(np.float32), names=np.array(KEYPOINT_NAMES), world="nerfstudio_z_up",
         units="metres", source="4danyone_gvhmr_mhr70")
print("skeleton", k.shape, "->", FS / "skeleton.npz")
