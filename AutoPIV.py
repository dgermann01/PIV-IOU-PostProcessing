# To run, open Fiji, go to File > New > Script...
# Set Language to Python at the bottom of the window, then paste this code.

import os
from ij import IJ, ImageStack, ImagePlus, WindowManager
from ij.gui import GenericDialog

def process_single_directory(input_dir, output_dir):
    """
    This function contains the core PIV processing logic for one
    directory of images using fixed, hardcoded parameters.
    """
    try:
        # Filter for common image types and ignore hidden files
        image_files = sorted([
            f for f in os.listdir(input_dir) 
            if not f.startswith('.') and f.lower().endswith(('.tif', '.tiff', '.jpg', '.jpeg', '.png'))
        ])
    except:
        IJ.log("Warning: Could not read from directory: {}. Skipping.".format(input_dir))
        return
        
    if len(image_files) < 2:
        return # Skip directories with less than 2 images

    # Get the parent folder name to use as a prefix, preventing overwrites.
    prefix = os.path.basename(input_dir)
    IJ.log("Processing {} image pairs in '{}' with prefix '{}'".format(len(image_files) - 1, input_dir, prefix))

    # Loop through sequential pairs of images
    for i in range(len(image_files) - 1):
        # Create the new filename format: FolderName_PIV_t1-t2.txt
        filename = "{}_PIV_t{}-t{}.txt".format(prefix, i + 1, i + 2)
        save_path = os.path.join(output_dir, filename)

        imp1 = IJ.openImage(os.path.join(input_dir, image_files[i]))
        imp2 = IJ.openImage(os.path.join(input_dir, image_files[i+1]))
        
        if imp1 is None or imp2 is None:
            IJ.log("  - Warning: Could not open an image. Skipping pair.")
            continue

        stack = ImageStack(imp1.getWidth(), imp1.getHeight())
        stack.addSlice(imp1.getProcessor())
        stack.addSlice(imp2.getProcessor())
        temp_stack_imp = ImagePlus("piv_pair", stack)
        
        # PIV parameters are now hardcoded here for simplicity.
        piv_args = (
            #"piv1=128 sw1=256 vs1=48 "
            #"piv2=64 sw2=128 vs2=24 "
            #"piv3=32 sw3=64 vs3=12 "
            #"piv1=64 sw1=128 vs1=32 "
            #"piv2=32 sw2=64 vs2=16 "
            #"piv3=16 sw3=32 vs3=8 "
            "piv1=192 sw1=384 vs1=96 "
            "piv2=96 sw2=192 vs2=48 "
            "piv3=48 sw3=96 vs3=24 "
            "correlation=0.3 "
            "postprocessing=NMT postprocessing_0=0.20 postprocessing_1=5 "
            "what=[Accept this PIV and output] "
            "save=[{}]".format(save_path)
        )
        
        IJ.run(temp_stack_imp, "iterative PIV(Advanced)...", piv_args)

        # --- Clean up ---
        all_titles = WindowManager.getImageTitles()
        for title in all_titles:
            if "PIV" in title or "Graph" in title:
                piv_result_imp = WindowManager.getImage(title)
                if piv_result_imp: piv_result_imp.close()
        imp1.close(); imp2.close(); temp_stack_imp.close()

def run_simplified_recursive_piv():
    """
    Main function with a simple dialog to select input/output folders
    and run a recursive PIV analysis. Both prompts start at the same base path.
    """
    # --- Define the default starting path for BOTH file browsers ---
    default_start_path = '/Users/bright_xiao/Desktop/Tang Lab/1-BateriaDynamicPacks-2025-06/Experiments/'
    
    # --- Create a Simple User Dialog ---
    gd = GenericDialog("Simplified Recursive PIV")
    gd.addDirectoryField("1. Select Input Directory to Search", default_start_path)
    # The key change is here: the output directory browser also starts at the base path.
    gd.addDirectoryField("2. Select Output Directory for Results", default_start_path)
    
    gd.showDialog()
    if gd.wasCanceled():
        print("Macro canceled by user.")
        return

    # --- Retrieve settings from the dialog ---
    input_dir = gd.getNextString()
    output_dir = gd.getNextString()
            
    print("Starting Recursive Batch PIV Process...")
    print("Input Directory: " + input_dir)
    print("Output Directory: " + output_dir)
    print("Using fixed internal PIV parameters.")
    
    IJ.runMacro("setBatchMode(true);")

    # --- Main Recursive Processing Loop ---
    for dirpath, dirnames, filenames in os.walk(input_dir):
        # Skip the output directory if it happens to be inside the input directory
        # This prevents the script from processing its own results.
        if os.path.realpath(dirpath).startswith(os.path.realpath(output_dir)):
            continue

        process_single_directory(dirpath, output_dir)

    IJ.runMacro("setBatchMode(false);")
    print("\n-------------------------------------------")
    print("--- Recursive batch macro finished! ---")
    print("All results saved to: " + output_dir)
    IJ.selectWindow("Log") # This line is disabled to prevent the error.

# --- Run the main function ---
if __name__ in ['__main__', '__builtin__']:
    run_simplified_recursive_piv()