use strict;
use warnings;

# $app->current_exception: the exact value a failing hook or route threw,
# visible while on_hook_exception runs.

use Test::More;
use Plack::Test;
use HTTP::Request::Common;
use File::Spec;
use Scalar::Util qw(refaddr);
use File::Basename ();

{
    package My::Exception;
    use overload '""' => sub { 'My::Exception: ' . $_[0]->{message} },
      fallback => 1;
    sub new { my ( $class, %args ) = @_; bless {%args}, $class }
}

{
    package My::FalseException;
    use overload 'bool' => sub {0}, '""' => sub {'false exception'},
      fallback => 1;
    sub new { bless {}, shift }
}

{
    # Comparing it in any way dies, but it can still be turned into the
    # string the Hook error message needs.
    package My::Touchy;
    use overload
      '""' => sub {'touchy'},
      'eq' => sub { die "eq called\n" },
      'ne' => sub { die "ne called\n" },
      '==' => sub { die "== called\n" };
    sub new { bless {}, shift }
}

my %seen;
my $obj    = My::Exception->new( message => 'boom' );
my $false  = My::FalseException->new;
my $touchy = My::Touchy->new;

{
    package App::CurrentException;
    use Dancer2;

    set logger => 'capture';
    set views  => File::Spec->catdir(
        File::Basename::dirname( File::Spec->rel2abs(__FILE__) ), 'views' );

    hook before => sub {
        my $path = request->path;
        $seen{before_current} = app->current_exception
          if $path eq '/route/dies';
        die $obj    if $path eq '/before/object';
        die $touchy if $path eq '/before/touchy';
        template 'index' if $path eq '/before/template';
    };

    hook before_template_render => sub { die $obj };

    hook on_hook_exception => sub {
        my ($app) = @_;
        $seen{hook_current} = $app->current_exception;
        $seen{has_request}  = $app->has_request;
    };

    get '/before/:what' => sub {'route ran'};

    get '/route/dies' => sub {
        $seen{route_current} = app->current_exception;
        die $obj;
    };
}

my $test       = Plack::Test->create( App::CurrentException->to_app );

sub request_ok {
    my ($path) = @_;
    %seen = ();
    return $test->request( GET $path );
}

subtest 'an object died in a before hook reaches on_hook_exception' => sub {
    request_ok('/before/object');
    ok ref $seen{hook_current}, 'it is a reference';
    is refaddr( $seen{hook_current} ), refaddr($obj),
      'current_exception is the same object';
    ok $seen{has_request}, 'the request is still available to the hook';
};

{
    package App::RawHook;
    use Dancer2;
    set logger => 'capture';

    hook on_hook_exception => sub { $seen{hook_current} = $_[0]->current_exception };

    get '/' => sub {'route ran'};
}

subtest 'a hook put in place with replace_hook' => sub {
    my $raw_app = App::RawHook->dancer_app;
    my $raw_test = Plack::Test->create( App::RawHook->to_app );
    my $thrown;
    $raw_app->replace_hook( 'core.app.before_request',
        [ sub { die $thrown } ] );
    $raw_app->compile_hooks;

    %seen   = ();
    $thrown = $obj;
    $raw_test->request( GET '/' );
    ok ref $seen{hook_current}, 'it is a reference';
    is refaddr( $seen{hook_current} ), refaddr($obj),
      'the object a raw hook died with';

    %seen   = ();
    $thrown = $false;
    $raw_test->request( GET '/' );
    ok ref $seen{hook_current}, 'it is a reference';
    is refaddr( $seen{hook_current} ), refaddr($false),
      'the false value, not "Zombie Error"';
};

subtest 'an engine hook run from an app hook' => sub {
    my $res = request_ok('/before/template');
    is $res->code, 500, 'the request fails with a 500';
    ok ref $seen{hook_current}, 'it is a reference';
    is refaddr( $seen{hook_current} ), refaddr($obj),
      'the innermost object';
};

subtest 'current_exception outside the exception hooks' => sub {
    request_ok('/route/dies');
    ok exists $seen{before_current}, 'the before hook ran';
    ok exists $seen{route_current},  'the route ran';
    is $seen{before_current}, undef, 'undef in a before hook';
    is $seen{route_current},  undef, 'undef in a route, before it dies';
};

subtest 'resolving never stringifies an object' => sub {
    my $res = request_ok('/before/touchy');
    is $res->code, 500, 'the request still ends in the usual 500';
    is refaddr( $seen{hook_current} ), refaddr($touchy),
      'current_exception is that object';
};

done_testing;
