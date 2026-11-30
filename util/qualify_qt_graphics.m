graphics_toolkit ("qt");
assert (strcmp (graphics_toolkit (), "qt"));

plot_window = figure ("visible", "on");
curve = plot (1:3, [1, 4, 9]);
wait_window = waitbar (0.5, "Qt graphics qualification");
drawnow ();

assert (isgraphics (plot_window, "figure"));
assert (isgraphics (wait_window, "figure"));
assert (isequal (get (curve, "ydata"), [1, 4, 9]));
close (wait_window);
close (plot_window);
disp ("QT_GRAPHICS=pass");
