#include <ctype.h>
#include <errno.h>
#include <limits.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define FRAME_CAPACITY 256
#define MAX_ARRAY_ELEMENTS 8

static void
reply_error (int request_id, const char *code)
{
  printf ("ERR %d %s\n", request_id, code);
  fflush (stdout);
}

static char *
next_token (char **cursor)
{
  while (**cursor && isspace ((unsigned char) **cursor))
    ++*cursor;
  if (! **cursor)
    return NULL;

  char *token = *cursor;
  while (**cursor && ! isspace ((unsigned char) **cursor))
    ++*cursor;
  if (**cursor)
    {
      **cursor = '\0';
      ++*cursor;
    }
  return token;
}

static int
parse_long_token (const char *token, long *value)
{
  errno = 0;
  char *end = NULL;
  long parsed = strtol (token, &end, 10);
  if (errno == ERANGE || end == token || ! end || *end)
    return -1;
  *value = parsed;
  return 0;
}

static int
parse_double_token (const char *token, double *value)
{
  char *end = NULL;
  double parsed = strtod (token, &end);
  if (end == token || ! end || *end || ! isfinite (parsed))
    return -1;
  *value = parsed;
  return 0;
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

      char *cursor = frame;
      char *token = next_token (&cursor);
      if (! token || strcmp (token, "REQ"))
        {
          reply_error (0, "BAD_FRAME");
          continue;
        }

      token = next_token (&cursor);
      long parsed_id = 0;
      if (! token || parse_long_token (token, &parsed_id)
          || parsed_id < 1 || parsed_id > INT_MAX)
        {
          reply_error (0, "BAD_REQUEST_ID");
          continue;
        }
      int request_id = (int) parsed_id;

      char *operation = next_token (&cursor);
      if (! operation || strlen (operation) > 31)
        {
          reply_error (request_id, "BAD_OPERATION");
          continue;
        }

      if (! strcmp (operation, "TEST_OVERSIZED_FRAME"))
        {
          token = next_token (&cursor);
          if (! token || next_token (&cursor))
            {
              reply_error (request_id, "BAD_FRAME");
              continue;
            }
          printf ("RES %d ", request_id);
          for (int i = 0; i < 300; ++i)
            putchar ('x');
          putchar ('\n');
          fflush (stdout);
          continue;
        }

      if (! strcmp (operation, "ADD_ONE_ARRAY"))
        {
          token = next_token (&cursor);
          long count = 0;
          if (! token || parse_long_token (token, &count) || count < 1)
            {
              reply_error (request_id, "BAD_ARRAY_LENGTH");
              continue;
            }
          if (count > MAX_ARRAY_ELEMENTS)
            {
              reply_error (request_id, "ARRAY_TOO_LARGE");
              continue;
            }

          double values[MAX_ARRAY_ELEMENTS];
          int valid = 1;
          for (long i = 0; i < count; ++i)
            {
              token = next_token (&cursor);
              if (! token || parse_double_token (token, &values[i]))
                {
                  valid = 0;
                  break;
                }
            }
          if (! valid || next_token (&cursor))
            {
              reply_error (request_id, "BAD_ARRAY_FRAME");
              continue;
            }

          for (long i = 0; i < count; ++i)
            {
              values[i] += 1.0;
              if (! isfinite (values[i]))
                {
                  valid = 0;
                  break;
                }
            }
          if (! valid)
            {
              reply_error (request_id, "RESULT_OUT_OF_RANGE");
              continue;
            }
          printf ("RES %d %ld", request_id, count);
          for (long i = 0; i < count; ++i)
            printf (" %.17g", values[i]);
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

      token = next_token (&cursor);
      double value = 0;
      if (! token || parse_double_token (token, &value)
          || next_token (&cursor))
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
