function SegmentationCorrection()

    % --- 1. SETUP ---
    fprintf('Please select the Experiment directory...\n');
    parent_folder = uigetdir('', 'Select Experiment Directory');
    if parent_folder == 0, fprintf('Folder selection cancelled. Exiting.\n'); return; end

    % Define the prefixes for the required subdirectories
    dir_prefixes = {'aDir1', 'aDir2', 'aDir3', 'aDir4'};
    dir_paths = cell(1, 4);
    found_all = true;

    fprintf('Searching for required subdirectories...\n');
    for i = 1:length(dir_prefixes)
        % Find subdirectories that start with the given prefix
        search_pattern = fullfile(parent_folder, [dir_prefixes{i}, '*']);
        found_dirs = dir(search_pattern);
        % Filter out any files, keeping only directories
        found_dirs = found_dirs([found_dirs.isdir]);
        
        if isempty(found_dirs)
            fprintf('--> ERROR: No subdirectory found starting with "%s"\n', dir_prefixes{i});
            found_all = false;
        else
            % Use the first match if multiple are found
            dir_paths{i} = fullfile(parent_folder, found_dirs(1).name);
            fprintf('--> Found: %s\n', dir_paths{i});
        end
    end

    if ~found_all
        error('One or more required subdirectories could not be found. Please check the folder structure.');
    end
    
    % Assign the found paths to the script variables

    video_folder = dir_paths{1};
    mask_folder = dir_paths{2};
    piv_folder = dir_paths{3};
    output_folder = dir_paths{4};

    % --- User Settings ---
    roi = [200, 800, 200, 800];
    min_overlap_fraction = 0.25;
    area_conservation_ratio = [0.5, 2];
    predicted_outline_color = 'green';
    child_outline_color = 'yellow'; 
    video_child_outline_color = 'yellow'; 
    corrected_outline_color = 'magenta';
    alignment_angle_std_dev_threshold = 90;
    tip_to_tip_angle_threshold = 30;
    
    % --- Pre-load Data ---
    fprintf('Pre-loading all image and mask files...\n');
    mask_file_structs = dir(fullfile(mask_folder, '*.png'));
    if isempty(mask_file_structs), error('No PNG mask files found.'); end
    try, [~, sort_idx] = sort_nat({mask_file_structs.name}); mask_file_structs = mask_file_structs(sort_idx); catch, end
    num_total_frames = length(mask_file_structs);
    all_masks = cell(1, num_total_frames);
    all_raw_images = cell(1, num_total_frames);
    for i = 1:num_total_frames
        all_masks{i} = imread(fullfile(mask_folder, mask_file_structs(i).name));
        [~, name_no_ext, ~] = fileparts(mask_file_structs(i).name);
        name_base = regexprep(name_no_ext, '_cp_masks$', '');
        raw_filepath = fullfile(video_folder, [name_base, '.tif']);
        if isfile(raw_filepath), all_raw_images{i} = imread(raw_filepath); else, fprintf('Warning: Original video frame not found for %s\n', mask_file_structs(i).name); end
    end
    % --- 3. MAIN SEQUENTIAL LOOP ---
    corrected_masks = all_masks; % Work on a copy
    t = 1;
    while t < num_total_frames
        frame_t1_idx = t;
        frame_t2_idx = t + 1;
        fprintf('\n--- Analyzing transition from Frame %d to %d ---\n', frame_t1_idx, frame_t2_idx);
        mask_t1 = corrected_masks{frame_t1_idx};
        mask_t2 = corrected_masks{frame_t2_idx};
        
        [~, name1_no_ext, ~] = fileparts(mask_file_structs(frame_t1_idx).name);
        name_base1 = regexprep(name1_no_ext, '_cp_masks$', '');
        [~, name2_no_ext, ~] = fileparts(mask_file_structs(frame_t2_idx).name);
        name_base2 = regexprep(name2_no_ext, '_cp_masks$', '');
        search_pattern = fullfile(piv_folder, sprintf('*%s*%s*.txt', name_base1, name_base2));
        piv_file_info = dir(search_pattern);
        
        piv_filepath = '';
        if isempty(piv_file_info)
            fprintf('--> WARNING: No PIV file found for transition %s -> %s\n', name_base1, name_base2);
        else
            if length(piv_file_info) > 1
                fprintf('--> WARNING: Multiple PIV files found for transition. Using the first one: %s\n', piv_file_info(1).name);
            end
            piv_filename = piv_file_info(1).name;
            piv_filepath = fullfile(piv_folder, piv_filename);
            fprintf('--> Using PIV file: %s\n', piv_filename);
        end
        
        if isempty(mask_t1) || isempty(mask_t2) || isempty(piv_filepath) || ~isfile(piv_filepath)
            fprintf('Data missing for this frame pair. Skipping.\n');
            t = t + 1; continue;
        end
        
        moved_mask = process_single_frame_piv(mask_t1, piv_filepath);
        current_split_events = find_split_events(moved_mask, mask_t2, frame_t2_idx);
        
        if isempty(current_split_events)
            fprintf('No split events found for this frame pair.\n');
            t = t + 1; continue;
        end
        fprintf('Found %d potential splits. Launching interactive session...\n', length(current_split_events));
        
        redo_frame = true;
        while redo_frame
            [user_choice, final_corrected_mask] = launch_interactive_session(current_split_events, mask_t2);
            if strcmp(user_choice, 'Accept')
                corrected_masks{frame_t2_idx} = final_corrected_mask;
                redo_frame = false;
                [~, name, ~] = fileparts(mask_file_structs(frame_t2_idx).name);
                output_filename = fullfile(output_folder, sprintf('%s_corrected.png', name));
                try
                    imwrite(uint16(final_corrected_mask), output_filename);
                    fprintf('Saved corrected mask for frame %d to: %s\n', frame_t2_idx, output_filename);
                catch ME
                    fprintf('ERROR: Could not save corrected mask for frame %d.\n', frame_t2_idx);
                    fprintf('Message: %s\n', ME.message);
                end
            else
                fprintf('Redoing classification for Frame %d -> %d.\n', frame_t1_idx, frame_t2_idx);
            end
        end
        t = t + 1;
    end
    
    fprintf('\n--- Workflow Complete ---\n');


    function [final_choice, final_mask] = launch_interactive_session(events, actual_mask)
        fig_pos = [100 100 1200 650];
        hFig = figure('Name', 'Interactive Curation Tool', 'Position', fig_pos, 'NumberTitle', 'off', 'CloseRequestFcn', @(s,e) uiresume(s));
        ax_Classifier = subplot(1, 2, 1, 'Parent', hFig);
        ax_Player = subplot(1, 2, 2, 'Parent', hFig);
        
        slider_x_start = 450;
        slider_width = fig_pos(3) - slider_x_start - 50;
        hSlider = uicontrol('Parent', hFig, 'Style', 'slider', 'Position', [slider_x_start 20 slider_width 20], 'Min', 1, 'Max', num_total_frames, 'Value', 1, 'SliderStep', [1/(num_total_frames-1), 10/(num_total_frames-1)]);
        addlistener(hSlider, 'Value', 'PostSet', @slider_callback);
        
        btn_correct = uicontrol('Parent', hFig, 'String', 'Merge the Two', 'Position', [50 20 120 40], 'Callback', @(s,e) classify_and_next('Correct Split'));
        btn_not_split = uicontrol('Parent', hFig, 'String', 'Not an Error', 'Position', [180 20 120 40], 'Callback', @(s,e) classify_and_next('Not a Split'));
        btn_select_merge = uicontrol('Parent', hFig, 'String', 'Select to Merge', 'Position', [310 20 120 40], 'Callback', @select_and_merge_callback, 'ForegroundColor', 'blue');
        
        btn_size = 30;
        margin = 10;
        btn_pos = [fig_pos(3) - btn_size - margin, fig_pos(4) - btn_size - margin, btn_size, btn_size];
        btn_recenter = uicontrol('Parent', hFig, 'Style', 'pushbutton', ...
                  'String', char(8635), ... 
                  'Position', btn_pos, ...
                  'BackgroundColor', [1 0.2 0.2], ... 
                  'ForegroundColor', 'white', ...
                  'FontSize', 14, ...
                  'FontWeight', 'bold', ...
                  'Callback', @recenter_callback);
        
        btn_accept = uicontrol('Parent', hFig, 'String', 'Accept & Continue', 'Position', [50 20 150 40], 'Visible', 'off', 'Callback', @accept_callback);
        btn_redo = uicontrol('Parent', hFig, 'String', 'Redo Frame', 'Position', [210 20 150 40], 'Visible', 'off', 'Callback', @redo_callback);
        current_case_idx = 1;
        num_cases_in_frame = length(events);
        classifications = cell(num_cases_in_frame, 1);
        final_choice = 'Redo';
        final_mask = actual_mask;
        original_mask_for_session = actual_mask; 
        display_case(current_case_idx);
        uiwait(hFig);
        
        function recenter_callback(~,~)
            event = events{current_case_idx};
            frame_of_event = event.frame_t2;
            set(hSlider, 'Value', frame_of_event);
            update_player_with_outlines(frame_of_event, event);
        end

        function select_and_merge_callback(~,~)
            set([btn_correct, btn_not_split, btn_select_merge, btn_recenter], 'Enable', 'off');
            title(ax_Classifier, 'Click on fragments to merge. Press Enter when done.', 'Color', 'blue');
            
            selected_labels = [];
            while true
                try
                    [x, y, button] = ginput(1);
                    if isempty(button) || button ~= 1, break; end
                    clicked_label = actual_mask(round(y), round(x));
                    if clicked_label > 0 && ~ismember(clicked_label, selected_labels)
                        selected_labels = [selected_labels; clicked_label];
                        fprintf('Selected label: %d\n', clicked_label);
                        plotBorders(ax_Classifier, actual_mask == clicked_label, 'blue', 2);
                    end
                catch
                    break;
                end
            end
            if length(selected_labels) >= 2
                fprintf('Merging selected labels...\n');
                surviving_label = min(selected_labels);
                labels_to_merge = selected_labels(selected_labels ~= surviving_label);
                for lbl_to_merge = labels_to_merge'
                    actual_mask(actual_mask == lbl_to_merge) = surviving_label;
                end
                final_mask = actual_mask;
            else
                fprintf('Merge cancelled. Not enough labels selected.\n');
            end
            
            classifications{current_case_idx} = 'Manual Merge';
            current_case_idx = current_case_idx + 1;
            
            if current_case_idx > num_cases_in_frame
                final_choice = 'Accept';
                uiresume(hFig);
            else
                display_case(current_case_idx);
                set([btn_correct, btn_not_split, btn_select_merge, btn_recenter], 'Enable', 'on');
            end
        end
        
        function display_case(case_idx)
            event = events{case_idx};
            frame_of_event = event.frame_t2;

            cla(ax_Classifier); 
            imshow(actual_mask, [], 'Parent', ax_Classifier); 
            hold(ax_Classifier, 'on');
            
            for i = 1:length(event.child_labels)
                label = event.child_labels(i);
                binary_mask = (actual_mask == label);
                plotBorders(ax_Classifier, binary_mask, child_outline_color, 1.5);
            end

            plotBorders(ax_Classifier, event.parent_mask, predicted_outline_color, 2);
            
            title(ax_Classifier, sprintf('CLASSIFY: Case %d of %d (Frame %d)', case_idx, num_cases_in_frame, frame_of_event));
            axis(ax_Classifier, [roi(1), roi(2), roi(3), roi(4)]); 
            hold(ax_Classifier, 'off');
            set(hSlider, 'Value', frame_of_event);

            update_player_with_outlines(frame_of_event, event);
        end

        function classify_and_next(choice)
            set([btn_correct, btn_not_split, btn_select_merge, btn_recenter], 'Enable', 'off');
            classifications{current_case_idx} = choice;
            current_case_idx = current_case_idx + 1;
            if current_case_idx > num_cases_in_frame
                show_verification_view();
            else
                display_case(current_case_idx);
                set([btn_correct, btn_not_split, btn_select_merge, btn_recenter], 'Enable', 'on');
            end
        end
        
        function show_verification_view()
            set([btn_correct, btn_not_split, btn_select_merge, btn_recenter], 'Visible', 'off');
            set([btn_accept, btn_redo], 'Visible', 'on');
            frame_of_event = events{1}.frame_t2;
            set(hSlider, 'Value', frame_of_event);
            
            final_mask = actual_mask;
            
            for i = 1:length(classifications)
                if strcmp(classifications{i}, 'Correct Split')
                    event = events{i};
                    child_labels = event.child_labels;
                    if length(child_labels) < 2, continue; end
                    
                    current_child_labels = [];
                    for j = 1:length(child_labels)
                        original_pixels = (original_mask_for_session == child_labels(j));
                        if any(original_pixels, 'all')
                           current_child_labels = [current_child_labels; unique(final_mask(original_pixels))];
                        end
                    end
                    current_child_labels = unique(current_child_labels);
                    current_child_labels(current_child_labels == 0) = [];
                    if length(current_child_labels) < 2, continue; end
                    
                    surviving_label = min(current_child_labels);
                    labels_to_merge = current_child_labels(current_child_labels ~= surviving_label);
                    
                    for lbl_to_merge = labels_to_merge'
                        final_mask(final_mask == lbl_to_merge) = surviving_label;
                    end
                end
            end
            cla(ax_Classifier);
            imshow(all_raw_images{frame_of_event}, [], 'Parent', ax_Classifier); hold(ax_Classifier, 'on');
            title(ax_Classifier, 'VERIFY: Original Fragments (Red) vs. Corrected Mask (Green)');
            axis(ax_Classifier, [roi(1), roi(2), roi(3), roi(4)]);
            
            for i = 1:length(classifications)
                if strcmp(classifications{i}, 'Correct Split')
                    event = events{i};
                    original_child_pixels = ismember(original_mask_for_session, event.child_labels);
                    if any(original_child_pixels, 'all')
                        root_label = mode(final_mask(original_child_pixels));
                        plotBorders(ax_Classifier, final_mask == root_label, corrected_outline_color, 5);
                        for j = 1:length(event.child_labels)
                            plotBorders(ax_Classifier, original_mask_for_session == event.child_labels(j), 'red', 0.5);
                        end
                    end
                end
            end
            hold(ax_Classifier, 'off');
        end
        
        function accept_callback(~,~), final_choice = 'Accept'; uiresume(hFig); end
        function redo_callback(~,~), final_choice = 'Redo'; uiresume(hFig); end
        function slider_callback(~,~), update_player_clean(round(get(hSlider, 'Value'))); end
        
        function update_player_clean(frame_idx)
             if frame_idx >= 1 && frame_idx <= num_total_frames && ~isempty(all_raw_images{frame_idx})
                imshow(all_raw_images{frame_idx}, [], 'Parent', ax_Player);
                title(ax_Player, sprintf('Original Video: Frame %d', frame_idx));
                axis(ax_Player, [roi(1), roi(2), roi(3), roi(4)]);
            end
        end
        
        function update_player_with_outlines(frame_idx, event)
            update_player_clean(frame_idx);
            hold(ax_Player, 'on');
            
            for j = 1:length(event.child_labels)
                plotBorders(ax_Player, actual_mask == event.child_labels(j), video_child_outline_color, 1.5);
            end
            hold(ax_Player, 'off');
        end
        
        if ishandle(hFig), delete(hFig); end
    end
    function events = find_split_events(moved_mask, actual_mask, frame_num)
        events = {};
        props_moved = regionprops(moved_mask, 'Centroid', 'PixelIdxList', 'Area');
        props_actual = regionprops(actual_mask, 'Area', 'PixelIdxList', 'Orientation', 'Centroid');
        if isempty(props_moved) || isempty(props_actual), return; end
        for i = 1:length(props_moved)
            if isempty(props_moved(i).Centroid) || props_moved(i).Area == 0, continue; end
            c = props_moved(i).Centroid;
            if ~(c(1) > roi(1) && c(1) < roi(2) && c(2) > roi(3) && c(2) < roi(4)), continue; end
            parent_area = props_moved(i).Area;
            moved_pixels = props_moved(i).PixelIdxList;
            overlapping_labels = unique(actual_mask(moved_pixels));
            overlapping_labels(overlapping_labels == 0) = [];
            significant_overlaps = [];
            for k = 1:length(overlapping_labels)
                label_k = overlapping_labels(k);
                if label_k > length(props_actual) || isempty(props_actual(label_k).Area) || props_actual(label_k).Area == 0, continue; end
                if (length(intersect(moved_pixels, props_actual(label_k).PixelIdxList)) / props_actual(label_k).Area) >= min_overlap_fraction
                    significant_overlaps = [significant_overlaps; label_k];
                end
            end
            if length(significant_overlaps) >= 2
                total_child_area = sum([props_actual(significant_overlaps).Area]);
                if ~(parent_area > 0 && (total_child_area / parent_area) >= area_conservation_ratio(1) && (total_child_area / parent_area) <= area_conservation_ratio(2))
                    continue;
                end
                
                passes_geometric_test = false;
                child_props = props_actual(significant_overlaps);
                
                if length(child_props) == 2
                    orientations = [child_props.Orientation];
                    angles_rad = deg2rad(2 * orientations);
                    mean_vector_x = mean(cos(angles_rad));
                    mean_vector_y = mean(sin(angles_rad));
                    R = sqrt(mean_vector_x^2 + mean_vector_y^2);
                    circular_std_dev_rad = sqrt(-2 * log(R));
                    circular_std_dev_deg = rad2deg(circular_std_dev_rad / 2);
                    
                    if circular_std_dev_deg < alignment_angle_std_dev_threshold
                        p1 = child_props(1); p2 = child_props(2);
                        vec_centroids = p2.Centroid - p1.Centroid;
                        angle_centroids = atan2d(-vec_centroids(2), vec_centroids(1));
                        diff1 = min(abs(p1.Orientation - angle_centroids), 180 - abs(p1.Orientation - angle_centroids));
                        diff2 = min(abs(p2.Orientation - angle_centroids), 180 - abs(p2.Orientation - angle_centroids));
                        if diff1 < tip_to_tip_angle_threshold && diff2 < tip_to_tip_angle_threshold
                            passes_geometric_test = true;
                        end
                    end
                else % For 3 or more children, check all pairs
                    pairs = nchoosek(1:length(child_props), 2);
                    for p_idx = 1:size(pairs, 1)
                        p1 = child_props(pairs(p_idx, 1));
                        p2 = child_props(pairs(p_idx, 2));
                        
                        vec_centroids = p2.Centroid - p1.Centroid;
                        angle_centroids = atan2d(-vec_centroids(2), vec_centroids(1));
                        diff1 = min(abs(p1.Orientation - angle_centroids), 180 - abs(p1.Orientation - angle_centroids));
                        diff2 = min(abs(p2.Orientation - angle_centroids), 180 - abs(p2.Orientation - angle_centroids));
                        if diff1 < tip_to_tip_angle_threshold && diff2 < tip_to_tip_angle_threshold
                            passes_geometric_test = true;
                            break; 
                        end
                    end
                end
                
                if passes_geometric_test
                    event.type = 'split';
                    event.frame_t2 = frame_num;
                    event.parent_label = i;
                    event.child_labels = significant_overlaps;
                    event.parent_mask = (moved_mask == i);
                    events{end+1} = event;
                end
            end
        end
    end
    function moved_mask = process_single_frame_piv(mask_t1, piv_filepath)
        piv_data = load(piv_filepath); 
        piv_x = piv_data(:, 1); 
        piv_y = piv_data(:, 2); 
        piv_u = piv_data(:, 13); 
        piv_v = piv_data(:, 14);
        
        F_u = scatteredInterpolant(piv_x, piv_y, piv_u, 'natural', 'none'); 
        F_v = scatteredInterpolant(piv_x, piv_y, piv_v, 'natural', 'none');
        
        props_t1 = regionprops(mask_t1, 'PixelList'); 
        image_size = size(mask_t1);
        moved_mask = zeros(image_size, 'like', mask_t1);
    
        for i = 1:length(props_t1)
            if isempty(props_t1(i).PixelList), continue; end
            
            pixel_coords = props_t1(i).PixelList;
            
            u = F_u(pixel_coords(:,1), pixel_coords(:,2)); 
            v = F_v(pixel_coords(:,1), pixel_coords(:,2));
            
            avg_u = median(u, 'omitnan');
            avg_v = median(v, 'omitnan');
            
            if isnan(avg_u) || isnan(avg_v)
                avg_u = 0;
                avg_v = 0;
            end
            
            new_pixel_coords = round(pixel_coords + [avg_u, avg_v]);
            
            new_pixel_coords(:,1) = max(min(new_pixel_coords(:,1), image_size(2)), 1);
            new_pixel_coords(:,2) = max(min(new_pixel_coords(:,2), image_size(1)), 1);
            
            linear_indices = sub2ind(image_size, new_pixel_coords(:,2), new_pixel_coords(:,1));
            moved_mask(linear_indices) = i;
        end
    end
    function plotBorders(ax, binary_mask, color_str, line_width, alpha_val)
        if nargin < 4, line_width = 1.5; end
        if nargin < 5, alpha_val = 1.0; end
        switch lower(color_str)
            case 'yellow', rgb = [1 1 0]; 
            case 'red', rgb = [1 0 0]; 
            case 'green',  rgb = [0 1 0]; 
            case 'blue', rgb = [0 0 1]; 
            case 'grey', rgb = [0.5 0.5 0.5];
            case 'magenta', rgb = [1 0 1];
            case 'cyan', rgb = [0 1 1];
            case 'purple', rgb =[147 112 219]/256;
            otherwise, rgb = [1 1 1]; 
        end
        final_color = [rgb, alpha_val];
        boundaries = bwboundaries(binary_mask, 'noholes');
        if ~isempty(boundaries)
            hold(ax, 'on');
            for k = 1:length(boundaries)
                plot(ax, boundaries{k}(:,2), boundaries{k}(:,1), 'Color', final_color, 'LineWidth', line_width);
            end
            hold(ax, 'off');
        end
    end
end