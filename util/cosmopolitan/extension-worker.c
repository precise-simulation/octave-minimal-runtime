#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define FRAME_CAPACITY 256

static void
reply_error (int request_id, const char *code)
{
  printf ("ERR %d %s\n", request_id, code);
  fflush (stdout);
}

int
main (int argc, char **argv)
{
  if (argc != 2 || strcmp (argv[1], "--rpc-worker"))
    return 64;

  char frame[FRAME_CAPACITY];

  puts ("READY 1");
  fflush (stdout);

  while (fgets (frame, sizeof (frame), stdin))
    {
      size_t length = strlen (frame);
      if (length == 0)
        continue;

      if (frame[length - 1] != '\n')
        {
          if (! feof (stdin))
            {
              int ch;
              while ((ch = fgetc (stdin)) != '\n' && ch != EOF)
                ;
              reply_error (0, "FRAME_TOO_LARGE");
            }
          else
            {
              reply_error (0, "UNTERMINATED_FRAME");
            }
          continue;
        }

      frame[strcspn (frame, "\r\n")] = '\0';
      if (! strcmp (frame, "EXIT 0"))
        {
          puts ("BYE 0");
          fflush (stdout);
          return 0;
        }

      int request_id = 0;
      char operation[32] = {0};
      char argument[64] = {0};
      char extra[2] = {0};
      int fields = sscanf (frame, "REQ %d %31s %63s %1s",
                           &request_id, operation, argument, extra);
      if (fields != 3)
        {
          reply_error (request_id, "BAD_FRAME");
          continue;
        }
      if (request_id < 1)
        {
          reply_error (0, "BAD_REQUEST_ID");
          continue;
        }
      if (! strcmp (operation, "TEST_OVERSIZED_FRAME"))
        {
          printf ("RES %d ", request_id);
          for (int i = 0; i < 300; ++i)
            putchar ('x');
          putchar ('\n');
          fflush (stdout);
          continue;
        }
      int add_one = ! strcmp (operation, "ADD_ONE");
      int identity = ! strcmp (operation, "IDENTITY");
      if (! add_one && ! identity)
        {
          reply_error (request_id, "UNKNOWN_OPERATION");
          continue;
        }

      char *end = NULL;
      double value = strtod (argument, &end);
      if (end == argument || ! end || *end || ! isfinite (value))
        {
          reply_error (request_id, "BAD_VALUE");
          continue;
        }

      double result = add_one ? value + 1.0 : value;
      if (! isfinite (result))
        {
          reply_error (request_id, "RESULT_OUT_OF_RANGE");
          continue;
        }

      printf ("RES %d %.17g\n", request_id, result);
      fflush (stdout);
    }

  return 3;
}
