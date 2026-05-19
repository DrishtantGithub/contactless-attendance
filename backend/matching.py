def match_templates(template1, template2, dist_thresh=15, angle_thresh=0.2):
    matches = 0

    for m1 in template1:
        for m2 in template2:
            dx = abs(m1['x'] - m2['x'])
            dy = abs(m1['y'] - m2['y'])
            dtheta = abs(m1['direction'] - m2['direction'])

            if dx < dist_thresh and dy < dist_thresh and dtheta < angle_thresh:
                matches += 1

    score = matches / max(len(template1), 1)
    return score
