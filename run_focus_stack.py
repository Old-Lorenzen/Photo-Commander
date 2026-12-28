import sys, os, glob, shutil
from shinestacker.core.framework import Job
from shinestacker.algorithms.stack_framework import CombinedActions
from shinestacker.algorithms.align_auto import AlignFramesAuto
from shinestacker.algorithms.balance import BalanceFrames
from shinestacker.algorithms.stack import FocusStack
from shinestacker.algorithms.pyramid import PyramidStack
from shinestacker.algorithms.depth_map import DepthMapStack

work_dir, out_file, algo_mode, do_align, do_balance = sys.argv[1:6]
os.makedirs(os.path.join(work_dir, "aligned"), exist_ok=True)
os.makedirs(os.path.join(work_dir, "stacked"), exist_ok=True)
os.chdir(work_dir)

job = Job("aperture_focus_stack")

if do_align == "1" or do_balance == "1":
    actions = []
    if do_align == "1":
        actions.append(AlignFramesAuto(name="align"))
    if do_balance == "1":
        actions.append(BalanceFrames(name="balance"))
    job.add_action(CombinedActions("prep", actions, input_path="input", output_path="aligned"))
    stack_input = "aligned"
else:
    stack_input = "input"

stack_algo = DepthMapStack() if algo_mode == "depth" else PyramidStack()
job.add_action(FocusStack("stack", stack_algo, input_path=stack_input, output_path="stacked"))
job.run()

results = sorted(glob.glob(os.path.join(work_dir, "stacked", "*.*")))
if not results:
    sys.exit(2)
shutil.copyfile(results[0], out_file)
print("OK:", out_file)
