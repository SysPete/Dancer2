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

my $test = Plack::Test->create( App::CurrentException->to_app );

sub do_request {
    my ($path) = @_;
    %seen = ();
    return $test->request( GET $path );
}

subtest 'an object died in a before hook reaches on_hook_exception' => sub {
    do_request('/before/object');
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
    my $res = do_request('/before/template');
    is $res->code, 500, 'the request fails with a 500';
    ok ref $seen{hook_current}, 'it is a reference';
    is refaddr( $seen{hook_current} ), refaddr($obj),
      'the innermost object';
};

subtest 'current_exception outside the exception hooks' => sub {
    do_request('/route/dies');
    ok exists $seen{before_current}, 'the before hook ran';
    ok exists $seen{route_current},  'the route ran';
    is $seen{before_current}, undef, 'undef in a before hook';
    is $seen{route_current},  undef, 'undef in a route, before it dies';
};

subtest 'resolving never stringifies an object' => sub {
    my $res = do_request('/before/touchy');
    is $res->code, 500, 'the request still ends in the usual 500';
    is refaddr( $seen{hook_current} ), refaddr($touchy),
      'current_exception is that object';
};


{
    package My::Counted;
    our $destroyed = 0;
    sub new { bless {}, shift }
    sub DESTROY { $destroyed++ }
}

BEGIN {
    package Dancer2::Plugin::CurrentExceptionBoom;
    use Dancer2::Plugin;
    plugin_hooks 'boom';
    plugin_keywords 'boom_now';
    sub boom_now { $_[0]->execute_plugin_hook('boom') }
}

# Objects the route app's hooks and routes throw, by name.
my ( %thrown, $own, $inner, @made, $last_thrown, $saved );

{
    package App::Route;
    use Dancer2;
    use Dancer2::Plugin::CurrentExceptionBoom;

    set logger => 'capture';
    set views  => File::Spec->catdir(
        File::Basename::dirname( File::Spec->rel2abs(__FILE__) ), 'views' );

    hook before => sub {
        $seen{before_current} = app->current_exception;
        my $path = request->path;
        die $thrown{before} if $path eq '/before';
        die My::Counted->new if $path eq '/halt-hook';
    };

    hook after => sub {
        my $path = request->path;
        die $inner if $path eq '/nested';
        die My::Counted->new if $path eq '/after';
    };

    hook before_file_render => sub { die $thrown{file} if $thrown{file} };

    hook before_template_render => sub {
        my $path = request->path;
        die $thrown{engine}
          if $path eq '/engine'
          || $path eq '/caught-own'
          || $path eq '/caught-own-string'
          || $path eq '/caught-in-context'
          || $path eq '/direct-wrapper';
        if ( $path eq '/repeated' ) {
            $last_thrown = My::Exception->new( message => 'same' );
            push @made, Scalar::Util::refaddr($last_thrown);
            die $last_thrown;
        }
        die My::Counted->new if $path eq '/unread' || $path eq '/delayed';
    };

    hook 'plugin.currentexceptionboom.boom' => sub { die $thrown{plugin} };

    hook on_hook_exception => sub {
        my ( $app, $error, $position ) = @_;
        $seen{hook_current}  = $app->current_exception;
        $seen{hook_position} = $position;
        $app->halt if $app->request->path eq '/halt-hook';
    };

    hook on_route_exception => sub {
        my ( $app, $error ) = @_;
        $seen{route_current} = $app->current_exception;
        $seen{error}         = $error;
        my $path = $app->has_request ? $app->request->path : '';
        if ( $path eq '/nested' ) {
            eval { $app->execute_hook( 'core.app.after_request', $app->response ) };
            $seen{nested_inner} = $seen{hook_current};
            $seen{nested_after} = $app->current_exception;
        }
        $app->halt if $path eq '/halt-route';
        die $thrown{handler} if $path eq '/handler-dies';
    };

    get '/before'   => sub {'route ran'};
    get '/object'   => sub { die $thrown{route} };
    get '/false'    => sub { die $thrown{route} };
    get '/file'     => sub { send_file \'body', content_type => 'text/plain' };
    get '/engine'   => sub { template 'index' };
    get '/plugin'   => sub { boom_now() };
    get '/caught-own' => sub { eval { template 'index' }; die $own };
    get '/caught-own-string' => sub {
        eval { template 'index' };
        die "own string error\n";
    };
    get '/caught-in-context' => sub {
        eval { template 'index' };
        die "context: $@";
    };
    get '/rethrow' => sub { die $saved };
    get '/repeated' => sub { eval { template 'index' }; template 'index' };
    get '/direct'   => sub { app->response_internal_error('a plain string') };
    get '/direct-wrapper' => sub {
        eval { template 'index' };
        app->response_internal_error($@);
    };
    get '/nested'   => sub { die $thrown{route} };
    get '/handler-dies' => sub { die $thrown{route} };
    get '/halt-route' => sub { die My::Counted->new };
    get '/halt-hook'  => sub {'route ran'};
    get '/after'    => sub {'route ran'};
    get '/route-error' => sub { die $thrown{route} };
    get '/unread'   => sub {
        eval { template 'index' };
        $saved = $@;
        'carried on';
    };
    get '/delayed'  => sub {
        delayed {
            eval { template 'index' };
            content 'carried on';
            done;
        };
    };
}

my $rtest = Plack::Test->create( App::Route->to_app );
sub route_ok {
    my ( $path, %set ) = @_;
    %seen   = ();
    %thrown = %set;
    return $rtest->request( GET $path );
}

sub is_same {
    my ( $got, $want, $name ) = @_;
    ok ref $got, "$name: it is a reference";
    is refaddr($got), refaddr($want), "$name: the same object";
}

subtest 'an object died in a route' => sub {
    route_ok( '/object', route => $obj );
    is_same( $seen{route_current}, $obj, 'current_exception' );
};

subtest 'a false exception died in a route' => sub {
    route_ok( '/false', route => $false );
    is_same( $seen{route_current}, $false, 'current_exception' );
    is $seen{error}, 'Zombie Error', 'the error argument is unchanged';
};

subtest 'a before hook error not halted by on_hook_exception' => sub {
    route_ok( '/before', before => $obj );
    is_same( $seen{route_current}, $obj, 'on_route_exception' );
};

subtest 'a file render hook that dies in a route' => sub {
    route_ok( '/file', file => $obj );
    is_same( $seen{route_current}, $obj, 'on_route_exception' );
};

subtest 'an engine hook that dies in a route' => sub {
    route_ok( '/engine', engine => $obj );
    is_same( $seen{route_current}, $obj, 'on_route_exception' );
};

subtest 'a plugin hook that dies in a route' => sub {
    route_ok( '/plugin', plugin => $obj );
    is_same( $seen{route_current}, $obj, 'on_route_exception' );
};

subtest 'a route that caught a hook error and threw its own' => sub {
    $own = My::Exception->new( message => 'own' );
    route_ok( '/caught-own', engine => $obj );
    is_same( $seen{route_current}, $own, 'the route\'s own object' );
};

# A string the route throws is only the hook's original if it starts with
# the hook's message; these must not match.
subtest 'a route that caught a hook error and threw its own string' => sub {
    route_ok( '/caught-own-string', engine => $obj );
    is $seen{route_current}, "own string error\n",
      'the route\'s own string, not the hook\'s object';
};

subtest 'a route that put a hook error inside its own message' => sub {
    route_ok( '/caught-in-context', engine => $obj );
    ok !ref $seen{route_current}, 'not the hook\'s object';
    like $seen{route_current}, qr/\Acontext: Hook error: /,
      'the route\'s own string';
};

subtest 'a repeated identical hook failure gives the latest object' => sub {
    @made = ();
    route_ok('/repeated');
    is scalar(@made), 2, 'the hook died twice';
    isnt $made[0], $made[1], 'with two different objects';
    is_same( $seen{route_current}, $last_thrown, 'the second object' );
};

subtest 'a direct call with a plain string gives that string' => sub {
    route_ok('/direct');
    is $seen{route_current}, 'a plain string', 'the string it was given';
};

subtest 'a direct call resolves a wrapper message' => sub {
    route_ok( '/direct-wrapper', engine => $obj );
    is_same( $seen{route_current}, $obj, 'the hook\'s object' );
};

subtest 'nested exception hooks' => sub {
    $inner = My::Exception->new( message => 'inner' );
    my $res = route_ok( '/nested', route => $obj );
    is $res->code, 500, 'a 500 response';
    is_same( $seen{nested_inner}, $inner, 'on_hook_exception' );
    is_same( $seen{nested_after}, $obj, 'on_route_exception afterwards' );
};

subtest 'an on_route_exception handler that dies' => sub {
    my $handler = My::Exception->new( message => 'handler' );
    my $res = route_ok( '/handler-dies', route => $obj, handler => $handler );
    is $res->code, 500, 'a 500 response';
    is_same( $seen{route_current}, $obj, 'on_route_exception' );
    is $seen{hook_position}, 'core.app.route_exception',
      'on_hook_exception runs for the handler';
    is_same( $seen{hook_current}, $handler, 'on_hook_exception' );
};

subtest 'halting leaves nothing behind' => sub {
    for my $path ( '/halt-route', '/halt-hook' ) {
        $My::Counted::destroyed = 0;
        route_ok($path);
        %seen = ();    # the handlers stored the object
        is $My::Counted::destroyed, 1, "$path: the exception is freed";
        route_ok('/object', route => $obj);
        is $seen{before_current}, undef,
          "$path: the next request starts with nothing";
    }
};

subtest 'an unhandled after hook error leaves nothing for the next request' => sub {
    $My::Counted::destroyed = 0;
    route_ok('/after');
    %seen = ();    # the handlers stored the object
    is $My::Counted::destroyed, 1, 'the after hook\'s object is freed';
    route_ok( '/route-error', route => $obj );
    is_same( $seen{route_current}, $obj, 'the route\'s own object' );

    # The same message as a string in a later request must not bring
    # back the earlier request's exception.
    my $res = route_ok('/after');
    %seen = ();
    ( $saved = $res->content ) =~ s/\AInternal Server Error\n\n//;
    like $saved, qr/\AException caught in /, 'the after hook\'s message';
    route_ok('/rethrow');
    is $seen{route_current}, $saved, 'the next request gets the string';
};

subtest 'an unread hook error is freed by the end of the request' => sub {
    $My::Counted::destroyed = 0;
    my $res = route_ok('/unread');
    %seen = ();
    is $res->content, 'carried on', 'the route carried on';
    is $My::Counted::destroyed, 1, 'the object is freed';

    like $saved, qr/\AHook error: /, 'the route kept the hook\'s message';
    route_ok('/rethrow');
    is $seen{route_current}, $saved, 'the next request gets the string';
};

# A delayed response runs its callback after dispatch has cleaned up, so
# nothing in dispatch is left to clear what a failing hook recorded there.
subtest 'a hook error in a delayed response is freed by its end' => sub {
    $My::Counted::destroyed = 0;
    my $res = route_ok('/delayed');
    %seen = ();
    is $res->content, 'carried on', 'the callback carried on';
    is $My::Counted::destroyed, 1, 'the object is freed';
};

{
    package App::NoRequest;
    use Dancer2;
    set logger => 'capture';

    hook before => sub { die $obj };
    hook on_hook_exception => sub {
        $seen{hook_current} = $_[0]->current_exception;
    };
}

# With no request to keep it with, the original is not kept at all.
subtest 'a hook that fails while no request is being handled' => sub {
    App::NoRequest->to_app;
    my $app = App::NoRequest->dancer_app;
    %seen = ();
    eval { $app->execute_hook( 'core.app.before_request', $app ); 1 };
    ok !$app->has_request, 'no request is being handled';
    like $seen{hook_current}, qr/\AHook error: /, 'the message';
};

subtest 'exception hooks with signatures keep working' => sub {
    plan skip_all => 'subroutine signatures need Perl 5.20' if $] < 5.020;

    # A string eval, so that Perl 5.14 never parses the signatures.
    my $app = eval <<'END_APP' or die $@;
        package App::Signatures;
        use Dancer2;
        use feature 'signatures';
        no warnings 'experimental::signatures';

        set logger => 'capture';

        our @route_args;
        hook on_route_exception => sub ( $app, $error ) {
            @route_args = ( $app, $error );
            $app->response->status(418);
            $app->halt('teapot');
        };

        hook on_hook_exception => sub ( $app, $error, $position ) {
            $app->response->status(418);
            $app->response->halt;
        };

        hook before => sub { die 'before' if request->path eq '/before' };

        get '/route'  => sub { die 'route' };
        get '/before' => sub {'route ran'};

        __PACKAGE__->to_app;
END_APP

    my $signature_test = Plack::Test->create($app);
    my $res = $signature_test->request( GET '/route' );
    is $res->code, 418, 'the handler can halt with its own response';
    is scalar @App::Signatures::route_args, 2,
      'a route error reaches a hook with ($app, $error)';
    like $App::Signatures::route_args[1], qr/\Aroute at /,
      'the hook was given the error';
    is $signature_test->request( GET '/before' )->code, 418,
      'a before hook error reaches a hook with ($app, $error, $position)';
};

done_testing;
